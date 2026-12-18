/*
  Nada automatic drip valve (ESP32) - server-controlled
  -----------------------------------------------------
  Nada's server decides. Every day it reads the weather for this farm, works out the litres the plot needs
  (crop, size, method, well salinity) and, at the start hour, sends this box an "open" command with the
  minutes and litres. The box only:
    - checks Nada every 30 s for commands (open N minutes / N litres, close),
    - opens the valve, counts the litres with the flow meter, closes when done,
    - reports every watering back to Nada (minutes, litres, automatic or manual).

  Fallback: if the box cannot reach Nada for more than 2 hours when the start hour comes, it waters once
  using the last plan Nada sent, and reports it when the connection returns.

  Problem alerts (with the flow meter), sent to Nada and shown in the app:
  The line's normal flow is learned by Nada's server from the litres this box counts in each watering,
  so the farmer never types it. Until the first watering is measured, the box stops on litres only and the
  flow checks below are off.
    burst    - flow more than 1.5 x the line's normal flow while watering: the valve closes at once
    lineleak - flow 15-50% above normal for 3 minutes while watering (broken pipe or dripper on the line)
    blockage - flow under 60% of normal for 2 minutes while watering (filter or drippers clogged, low pressure)
    nowater  - nothing flowing 2 minutes after opening (pump off, dry well): the valve closes
    leak     - more than 1 litre passing in 10 minutes while the valve is closed (valve passing or a leak)

  Safety: relay OFF at power-up, hard limit of 180 minutes per run, closes on its own timer even if the
  connection drops, closes if no water flows for 2 minutes, and a normally-closed valve shuts on power loss.

  Board: any ESP32 dev board (Arduino core for ESP32 v2 or v3).
  Libraries: WiFiManager (tzapu) and ArduinoJson (v7).
*/
#include <WiFi.h>
#include <WiFiManager.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include <time.h>

// ---------- settings you may need to change ----------
#if CONFIG_IDF_TARGET_ESP32S3
// ESP32-S3 DevKitC (for example ESP32-S3-N16R8): GPIO26-37 are used by the memory chips, so other pins are used.
#define RELAY_PIN 6           // relay input (pin marked 6)
#define RELAY_ON  HIGH        // HIGH with the BC547 transistor (pin 6 HIGH = transistor pulls relay IN to GND = on)
#define FLOW_PIN  7           // flow meter signal (yellow wire, through the 10k/20k divider), pin marked 7
#ifdef RGB_BUILTIN
#define LED_PIN   RGB_BUILTIN // the board's colour LED (on = watering, blinking = setting up / offline)
#else
#define LED_PIN   48
#endif
#else
// Classic ESP32 DevKit (ESP32-WROOM-32)
#define RELAY_PIN 26          // relay input
#define RELAY_ON  HIGH        // HIGH with the BC547 transistor (pin 6 HIGH = transistor pulls relay IN to GND = on)
#define FLOW_PIN  27          // flow meter signal (yellow wire)
#define LED_PIN   2           // on = watering, blinking = setting up / offline
#endif
#define BTN_PIN   0           // BOOT button: press = open 10 min / close, hold 3 s = new Wi-Fi, hold 10 s = forget Wi-Fi and pairing
const bool  HAS_FLOW_METER = true;
const float PULSES_PER_LITRE = 450.0;   // YF-S201 = about 450
const char* SUPA_URL = "https://axypqnmwwcwmalmrjzfu.supabase.co/rest/v1";
const char* SUPA_KEY = "sb_publishable_EwitmgqNIAd0hPvciL8D1A_qbK9TgmA"; // public key, same as the app
const char* FW = "esp32-3.2";
const uint32_t SYNC_MS = 5000UL;                // how often to ask Nada for commands
const uint32_t OFFLINE_FALLBACK_MS = 2UL * 3600UL * 1000UL;
const uint32_t MAX_RUN_MS = 180UL * 60UL * 1000UL;
// ------------------------------------------------------

struct Config { bool ok = false; String mode = "auto"; int startHour = 5; bool skipToday = false; float flow = 10; bool flowKnown = false; bool demo = false; } cfg;
struct Plan { String day; float minutes = 0, litres = 0; } lastPlan;       // last plan Nada sent (kept for the fallback)
struct Run { bool on = false; String src = "manual"; uint32_t t0 = 0, ms = 0, p0 = 0; float targetL = 0;
             uint32_t wT = 0, wP = 0, lowSince = 0, highSince = 0; bool lowSent = false, highSent = false; uint32_t zeroSince = 0; } run;   // w* = 30 s flow window

Preferences prefs;
String devKey, lastAutoDay;
volatile uint32_t pulses = 0;
uint32_t lastSync = 0, lastServerOk = 0, btnDown = 0, leakT = 0, leakP = 0;

// Electrical noise (relay and valve switching, loose wires) can look like thousands of flow pulses.
// A YF-S201 gives at most about 225 pulses a second (30 L/min), so pulses closer than 3 ms apart are noise,
// and so is anything in the first 0.4 s after the valve switches.
const uint32_t MIN_PULSE_US = 3000;
volatile uint32_t lastPulseUs = 0, quietUntil = 0, noisePulses = 0;
void IRAM_ATTR onPulse() {
  uint32_t u = micros();
  if ((int32_t)(millis() - quietUntil) < 0 || u - lastPulseUs < MIN_PULSE_US) { noisePulses++; return; }
  lastPulseUs = u; pulses++;
}

int ledNow = -1;   // write the light only when it changes (the S3's colour LED flickers if rewritten all the time)
void led(bool on) { if (ledNow != (int)on) { ledNow = on; digitalWrite(LED_PIN, on ? HIGH : LOW); } }
// RELAY_ON LOW: the pin pulls IN to GND for "on" and lets go ("open drain") for "off", so the relay board's own
// 5 V pull-up switches it fully off (a 3.3 V "high" is not enough to switch off many 5 V relay boards).
void valve(bool open) {
  quietUntil = millis() + 400;   // ignore the switching spike
  if (RELAY_ON == LOW) digitalWrite(RELAY_PIN, open ? LOW : HIGH);
  else digitalWrite(RELAY_PIN, open ? HIGH : LOW);
  led(open);
}

String today() { struct tm t; if (!getLocalTime(&t, 50)) return ""; char b[11]; strftime(b, sizeof b, "%Y-%m-%d", &t); return String(b); }
int hourNow() { struct tm t; if (!getLocalTime(&t, 50)) return -1; return t.tm_hour; }

// normal time, or the shorter demo-mode time (demo mode is switched on in the app)
uint32_t T(uint32_t normal, uint32_t demo) { return cfg.demo ? demo : normal; }

float runLitres() {
  if (HAS_FLOW_METER) return (pulses - run.p0) / PULSES_PER_LITRE;
  return (millis() - run.t0) / 60000.0f * cfg.flow;
}

// ---------- talking to Nada (Supabase RPC) ----------
bool rpc(const char* fn, JsonDocument& body, JsonDocument& out) {
  if (WiFi.status() != WL_CONNECTED) return false;
  WiFiClientSecure c; c.setInsecure(); // hackathon build; pin the root certificate for production
  HTTPClient h; h.setTimeout(15000);
  if (!h.begin(c, String(SUPA_URL) + "/rpc/" + fn)) return false;
  h.addHeader("apikey", SUPA_KEY); h.addHeader("Content-Type", "application/json");
  String s; serializeJson(body, s);
  int code = h.POST(s); String r = h.getString(); h.end();
  if (code < 200 || code >= 300) { Serial.printf("%s -> %d %s\n", fn, code, r.c_str()); return false; }
  if (r.length() == 0) return true;
  return !deserializeJson(out, r);
}

void sendAlert(const char* kind, float value) {
  Serial.printf("ALERT %s %.1f\n", kind, value);
  JsonDocument b, o; b["p_key"] = devKey; b["p_kind"] = kind; b["p_value"] = round(value * 10) / 10.0;
  rpc("nada_dev_alert", b, o);
}

// ---------- watering ----------
void startRun(float minutes, float litres, const String& src) {
  if (minutes <= 0) return;
  if (run.on) valve(false);
  run.on = true; run.src = src; run.t0 = millis(); run.p0 = pulses;
  run.ms = min((uint32_t)(minutes * 60000.0f), MAX_RUN_MS);
  run.targetL = litres > 0 ? litres : minutes * cfg.flow;
  run.wT = millis(); run.wP = pulses; run.lowSince = 0; run.lowSent = false; run.highSince = 0; run.highSent = false; run.zeroSince = 0;
  valve(true);
  Serial.printf("OPEN %.1f min, %.0f L (%s)\n", minutes, run.targetL, src.c_str());
}

void sendPendingReport() {
  String p = prefs.getString("pending", "");
  if (!p.length() || !devKey.length()) return;
  JsonDocument b, o; if (deserializeJson(b, p)) { prefs.remove("pending"); return; }
  b["p_key"] = devKey;
  if (rpc("nada_dev_run", b, o)) { prefs.remove("pending"); Serial.println("Report sent"); }
}

void stopRun() {
  if (!run.on) return;
  valve(false); run.on = false; leakT = millis(); leakP = pulses;
  float mins = (millis() - run.t0) / 60000.0f, litres = runLitres();
  Serial.printf("CLOSED after %.1f min, %.2f L (%lu pulses, %lu noise pulses ignored)\n", mins, litres, (unsigned long)(pulses - run.p0), (unsigned long)noisePulses);
  JsonDocument b;
  b["p_minutes"] = round(mins * 10) / 10.0; b["p_litres"] = round(litres * 100) / 100.0;
  b["p_planned_l"] = round(run.targetL); b["p_source"] = run.src;
  String s; serializeJson(b, s); prefs.putString("pending", s);   // kept until Nada confirms it
  sendPendingReport();
  lastSync = 0;
}

// ---------- ask Nada what to do ----------
void sync() {
  JsonDocument b, o;
  b["p_key"] = devKey; b["p_state"] = run.on ? "open" : "closed"; b["p_fw"] = FW; b["p_plan_min"] = nullptr; b["p_plan_l"] = nullptr;
  static uint32_t lvP = 0, lvT = 0;                    // live flow: litres so far and L/min since the last check-in
  if (run.on && HAS_FLOW_METER) {
    uint32_t p = pulses, t = millis();
    float lpm = (lvT && t > lvT && p >= lvP) ? (p - lvP) / PULSES_PER_LITRE / ((t - lvT) / 60000.0f) : 0;
    b["p_live_l"] = round(runLitres() * 100) / 100.0; b["p_live_lpm"] = round(lpm * 10) / 10.0;
    lvP = p; lvT = t;
  } else { lvP = 0; lvT = 0; }
  if (!rpc("nada_dev_sync", b, o)) return;
  lastServerOk = millis();
  cfg.mode = o["mode"] | "auto"; cfg.startHour = o["start_hour"] | 5; cfg.skipToday = o["skip_today"] | false;
  cfg.flow = o["flow_lpm"] | 10.0f; cfg.flowKnown = o["flow_measured"] | false; cfg.demo = o["demo"] | false; cfg.ok = true;
  String cs = cfg.mode + "|" + String(cfg.startHour) + "|" + String(cfg.flow, 2);
  if (cs != prefs.getString("cfg", "")) prefs.putString("cfg", cs);   // so the fallback still works after a restart
  if (!o["plan_day"].isNull()) {
    lastPlan.day = o["plan_day"].as<String>(); lastPlan.minutes = o["plan_min"] | 0.0f; lastPlan.litres = o["plan_l"] | 0.0f;
    prefs.putString("plan", lastPlan.day + "|" + String(lastPlan.minutes, 1) + "|" + String(lastPlan.litres, 0));
  }
  if (o["auto_done"] | false) { String d = today(); if (d.length() && lastAutoDay != d) { lastAutoDay = d; prefs.putString("auto", d); } }
  const char* cmd = o["cmd"] | "";
  if (!strcmp(cmd, "open")) startRun(o["cmd_min"] | 10, o["cmd_litres"] | 0.0f, String(o["cmd_src"] | "manual"));
  else if (!strcmp(cmd, "close")) stopRun();
  sendPendingReport();
}

void pairIfNeeded(const String& code) {
  if (devKey.length() || code.length() < 6) return;
  JsonDocument b, o; b["p_code"] = code;
  if (rpc("nada_dev_pair", b, o)) { devKey = o["key"].as<String>(); prefs.putString("key", devKey); Serial.println("Paired"); }
}

void forgetWifi() { valve(false); WiFiManager wm; wm.resetSettings(); delay(500); ESP.restart(); } // keeps pairing
void forgetAll() { valve(false); prefs.clear(); WiFiManager wm; wm.resetSettings(); delay(500); ESP.restart(); }

void setup() {
  digitalWrite(RELAY_PIN, !RELAY_ON); pinMode(RELAY_PIN, RELAY_ON == LOW ? OUTPUT_OPEN_DRAIN : OUTPUT); valve(false); // closed before anything else
  pinMode(LED_PIN, OUTPUT); pinMode(BTN_PIN, INPUT_PULLUP);
  if (HAS_FLOW_METER) { pinMode(FLOW_PIN, INPUT_PULLUP); attachInterrupt(digitalPinToInterrupt(FLOW_PIN), onPulse, FALLING); }
  Serial.begin(115200);
  prefs.begin("nada", false);
  devKey = prefs.getString("key", ""); lastAutoDay = prefs.getString("auto", "");
  String p = prefs.getString("plan", "");
  int a = p.indexOf('|'), z = p.lastIndexOf('|');
  if (a > 0 && z > a) { lastPlan.day = p.substring(0, a); lastPlan.minutes = p.substring(a + 1, z).toFloat(); lastPlan.litres = p.substring(z + 1).toFloat(); }

  String cs = prefs.getString("cfg", "");
  int c1 = cs.indexOf('|'), c2 = cs.lastIndexOf('|');
  if (c1 > 0 && c2 > c1) { cfg.mode = cs.substring(0, c1); cfg.startHour = cs.substring(c1 + 1, c2).toInt(); cfg.flow = cs.substring(c2 + 1).toFloat(); cfg.ok = true; }

  WiFiManager wm;
  WiFiManagerParameter pCode("code", "Nada pairing code (6 letters)", "", 6);
  if (!devKey.length()) wm.addParameter(&pCode);
  wm.setConfigPortalTimeout(300);
  if (!wm.autoConnect("Nada-Valve")) Serial.println("No Wi-Fi yet; will keep trying");
  configTzTime("<+04>-4", "pool.ntp.org", "time.google.com"); // UAE time
  if (WiFi.status() == WL_CONNECTED) {
    pairIfNeeded(String(pCode.getValue()).substring(0, 6));
    if (!devKey.length()) { Serial.println("Pairing failed: check the code"); wm.resetSettings(); delay(1000); ESP.restart(); }
  }
}

void loop() {
  // button: short press opens 10 min or closes; hold 3 s and let go = new Wi-Fi (pairing kept); hold 10 s = forget everything
  if (digitalRead(BTN_PIN) == LOW) { if (!btnDown) btnDown = millis(); uint32_t h = millis() - btnDown; digitalWrite(LED_PIN, h > 3000 ? ((millis() / 100) % 2) : digitalRead(LED_PIN)); if (h > 10000) forgetAll(); }
  else if (btnDown) { uint32_t h = millis() - btnDown; btnDown = 0;
    if (h > 3000) forgetWifi();
    else if (h > 50 && h < 1500) { if (run.on) stopRun(); else startRun(10, 0, "manual"); } }

  if (run.on) {
    uint32_t el = millis() - run.t0;
    bool enough = HAS_FLOW_METER && runLitres() >= run.targetL;
    bool noWater = HAS_FLOW_METER && el > T(120000UL, 45000UL) && runLitres() < 0.5f; // nothing flowing after 2 min
    bool burst = false, supplyLost = false;
    if (HAS_FLOW_METER && millis() - run.wT >= T(30000UL, 10000UL)) { // flow rate over the last 30 s (10 s in demo mode)
      float lpm = (pulses - run.wP) / PULSES_PER_LITRE / ((millis() - run.wT) / 60000.0f);
      run.wT = millis(); run.wP = pulses;
      // supply stopped in the middle of a run (tap closed, pump off, tank empty): close and alert
      if (el > T(60000UL, 15000UL) && runLitres() >= 0.5f) {
        if (lpm < 0.2f) { if (!run.zeroSince) run.zeroSince = millis(); else if (millis() - run.zeroSince >= T(60000UL, 10000UL)) supplyLost = true; }
        else run.zeroSince = 0;
      }
      if (el > T(60000UL, 15000UL) && cfg.flowKnown && cfg.flow > 0) {
        if (lpm > 1.5f * cfg.flow) { burst = true; sendAlert("burst", lpm); }
        else if (lpm > 1.15f * cfg.flow) {                            // more than normal: water escaping from the line
          run.lowSince = 0; if (!run.highSince) run.highSince = millis();
          if (!run.highSent && millis() - run.highSince > T(180000UL, 30000UL)) { run.highSent = true; sendAlert("lineleak", lpm - cfg.flow); }
        }
        else if (lpm > 0.2f && lpm < 0.6f * cfg.flow) {
          run.highSince = 0; if (!run.lowSince) run.lowSince = millis();
          if (!run.lowSent && millis() - run.lowSince > T(120000UL, 30000UL)) { run.lowSent = true; sendAlert("blockage", lpm); }
        } else { run.lowSince = 0; run.highSince = 0; }
      }
    }
    if (noWater || supplyLost) sendAlert("nowater", runLitres());
    if (el >= run.ms || el >= MAX_RUN_MS || enough || noWater || supplyLost || burst) stopRun();
  } else if (HAS_FLOW_METER && millis() - leakT > T(600000UL, 60000UL)) { // valve closed: check every 10 min (1 min in demo mode)
    float l = (pulses - leakP) / PULSES_PER_LITRE;
    if (l > 1.0f) sendAlert("leak", l);
    leakT = millis(); leakP = pulses;
  }

  if (WiFi.status() != WL_CONNECTED) { static uint32_t lastTry = 0; if (millis() - lastTry > 60000UL) { lastTry = millis(); WiFi.reconnect(); } }
  if (devKey.length() && millis() - lastSync > SYNC_MS) { lastSync = millis(); sync(); }

  // fallback: Nada unreachable for 2 h at the start hour -> water once with the last plan Nada sent
  String d = today(); int h = hourNow();
  bool serverLost = lastServerOk == 0 || millis() - lastServerOk > OFFLINE_FALLBACK_MS;
  if (cfg.ok && serverLost && d.length() && h >= cfg.startHour && h < cfg.startHour + 3 && cfg.mode == "auto" && !cfg.skipToday
      && lastAutoDay != d && !run.on && lastPlan.minutes > 0) {
    lastAutoDay = d; prefs.putString("auto", d);
    Serial.println("Nada unreachable: watering with the last plan");
    startRun(lastPlan.minutes, lastPlan.litres, "auto");
  }

  if (run.on) led(true);
  else if (!devKey.length() || WiFi.status() != WL_CONNECTED) led((millis() / 400) % 2);
  else led(false);
  delay(20);
}

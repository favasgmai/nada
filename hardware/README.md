# Nada automatic drip valve (ESP32)

A small box that opens a farm's drip line when Nada tells it to, delivers exactly the litres Nada calculated for today, and closes it by itself. Everything is controlled by Nada's server and the app: **Water → Watering → Automatic drip valve**.

## Who decides: Nada's server

Once the farmer registers the plot and pairs the box, **Nada's server does the thinking** (edge function `nada-valves`, every 5 minutes):

1. Once a day, or right after the farmer changes a setting, it reads today's **evaporation (ET0)** and **rain** for the farm from Open-Meteo.
2. It works out the need: `mm = ET0 × crop factor − 0.8 × rain`, then `litres = mm × area ÷ efficiency ÷ (1 − LR)`, with `LR = ECw ÷ (2 × max ECe)` to flush salt (FAO 29, drip). Minutes = litres ÷ line flow, capped at 180. The line flow is never typed in: Nada learns it from the litres the flow meter counts in each watering. Until the first watering is measured, the box stops when the planned litres are delivered (3-hour safety limit).
3. When the plot's start hour comes (and automatic is on and today isn't skipped), it sends the box an **open** command with the minutes and litres. No watering is sent if the need is zero (rain or cool weather).

The box checks Nada every 30 seconds, opens, counts the litres with the flow meter, closes when the litres are delivered or the time is up, and reports the run. Nada then counts the litres saved against the farmer's usual watering.

From the app the farmer can also **Water today's plan now**, **Open 10 min**, **Close now**, **Skip today** or turn automatic **off**.

**If the box can't reach Nada** for more than 2 hours when the start hour comes, it waters once using the last plan Nada sent, and reports it when the connection returns.

## Parts (one valve)

| Part | Notes |
|---|---|
| ESP32 dev board | Classic ESP32 DevKit (WROOM-32) or ESP32-S3 DevKitC (for example N16R8). The sketch picks the pins for the board you compile for |
| 1-channel 5 V relay module | Opto-isolated if possible |
| 12 V **normally-closed** solenoid valve | Sized for the drip main (½" or ¾"). Normally closed means it shuts if power is lost |
| Hall-effect flow meter (YF-S201 or similar), needed for flow learning and leak alerts | Measures real litres. Set `PULSES_PER_LITRE` for your model |
| 12 V 2 A power adapter + 12 V→5 V buck converter | Powers the valve and the ESP32 from one supply |
| 1N4007 diode | Across the solenoid coil (stripe to +12 V) to protect the relay |
| IP65 junction box, cable glands, wires | The box lives outside |

Farms without Wi-Fi coverage at the valve can use a 4G pocket router. After one sync the box keeps watering on its own even with no connection, using the last good weather.

## Wiring

```
12 V adapter (+) ──┬───────────────► Relay COM
                   │                 Relay NO ─────► Solenoid (+)
                   │                 Solenoid (−) ─► 12 V adapter (−)
                   │                 1N4007 across the solenoid: stripe to (+)
                   └─► Buck converter IN ─► OUT 5 V ─► ESP32 5V / VIN
                                                  GND ─► ESP32 GND ─► Relay GND

ESP32 GPIO26 ──► Relay IN          (relay VCC ─► 5 V)      ESP32-S3: GPIO6
ESP32 GPIO27 ◄── 10k ◄── Flow meter signal (yellow); 20k from GPIO27 to GND   ESP32-S3: GPIO7
                  Flow meter red ─► 5 V, black ─► GND
ESP32 GPIO2  = on-board LED (on = watering, blinking = setting up / offline)   ESP32-S3: the RGB LED
ESP32 GPIO0  = BOOT button (press = open 10 min or close, hold 3 s and let go = change Wi-Fi, pairing kept; hold 10 s = reset Wi-Fi and pairing)
```

**Relay driver (needed for most 5 V relay boards).** The ESP32 gives only 3.3 V, which is not enough to switch a
5 V "active low" relay board fully off. Drive it through an NPN transistor on a breadboard:

```
ESP32 pin 6 ──1 kΩ──► BC547 base (middle leg)
BC547 emitter (right leg, flat face toward you) ──► GND
BC547 collector (left leg) ──► Relay IN
```

With the transistor, keep `RELAY_ON HIGH` (the default). Without it, a relay board that turns on at 3.3 V may work too.

**Valve power.** Use a 12 V DC normally-closed valve (as drawn above). A 24 V AC irrigation valve (for example Rain RN
with two black wires) needs a 24 V AC transformer on COM/NO instead, and no diode.

## Install the software

1. Install the **Arduino IDE** and add the ESP32 boards (Boards Manager: "esp32" by Espressif).
2. Library Manager: install **WiFiManager** (by tzapu) and **ArduinoJson** (version 7).
3. Open `nada_valve/nada_valve.ino`, choose your ESP32 board and port, and upload.

## Pair it with Nada

1. In Nada, set up the plot under **Water → Watering**, then tap **+ Connect a valve to this plot**, choose Automatic (and one of the 3 suggested times) or Manual. Nada shows a **6-letter code** (valid for 24 hours).
2. Power the box. On your phone, join the Wi-Fi **Nada-Valve**. A setup page opens.
3. Pick the farm Wi-Fi, enter its password and the 6-letter code, and save.
4. Within a minute the app shows **Online · closed**. Tap **Open 10 min** to test.

## No hardware yet?

Open **valve-sim.html** (linked under the valve card in the app). It pairs with the same code and runs the same logic as the box, with a demo speed where one minute takes one second. Use it for the demo video.

## Safety

- The relay is switched off before anything else at power-up.
- Every watering has a hard limit of 180 minutes, and the box closes on its own timer even if Wi-Fi drops.
- If the flow meter sees no water after 2 minutes, the valve closes (dry well or blocked line).
- Leak alerts reach the farmer's phone as notifications (turn on **🔔 Leak alerts on this phone** in the app):
  - water passing while the valve is closed,
  - a leak in the drip line while watering (flow 15–50% above normal for 3 minutes),
  - a burst (flow over 1.5× normal: the valve closes at once), a blockage, no water, or the valve going offline.
- A normally-closed valve shuts if the power fails.
- Keep 12 V wiring and the relay inside a sealed box, away from the water.

## Notes

- The sketch skips certificate checks to keep the hackathon build simple (`setInsecure()`). For a production build, pin the root certificates for supabase.co and open-meteo.com.
- The public key in the sketch is the same publishable key the app uses. A valve can only act on its own record through its private device key, which it gets when it pairs.

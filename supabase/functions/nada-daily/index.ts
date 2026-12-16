// Nada: daily watering message for every registered farmer.
// Runs every hour (pg_cron). Farmers whose send hour (Asia/Dubai) is now get today's message.
// POST {"token": "..."} sends today's message to that one farmer right away ("Send me today's message now").
// WhatsApp is used only when WA_TOKEN and WA_PHONE_ID secrets are set; otherwise the message is stored as a preview.
import { createClient } from "jsr:@supabase/supabase-js@2";

// kc, m² per unit, and the soil salinity at which yield reaches zero (FAO 29), for the leaching extra with salty water
const CROPS: Record<string, { kc: number; per: number; maxEce: number }> = { lawn: { kc: .65, per: 1, maxEce: 22.5 }, palm: { kc: .8, per: 20, maxEce: 31.8 }, veg: { kc: .85, per: 1, maxEce: 12.6 }, tree: { kc: .7, per: 10, maxEce: 7.95 } };
const EFF: Record<string, number> = { drip: .9, sprinkler: .7, hose: .5 };
const PEAK_ET = 9; // mm/day on a hot UAE summer day
const TXT = {
  en: { hi: (n: string, h: number) => `${h >= 12 ? "Good evening" : "Good morning"}${n ? " " + n : ""} 🌴`, head: "Today's watering from Nada:", min: "min", L: "L", best: "after sunset or before dawn", bestL: "Best time", et: "Evaporation today", none: "no watering needed" },
  ar: { hi: (n: string, h: number) => `${h >= 12 ? "مساء الخير" : "صباح الخير"}${n ? " " + n : ""} 🌴`, head: "ري اليوم من ندى:", min: "دقيقة", L: "لتر", best: "بعد غروب الشمس أو قبل الفجر", bestL: "أفضل وقت", et: "التبخّر اليوم", none: "لا حاجة للري" },
};
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const nf = (v: number) => new Intl.NumberFormat("en-US", { maximumFractionDigits: 0 }).format(v);

async function et0For(points: { lat: number; lon: number }[]) {
  const key = (p: { lat: number; lon: number }) => `${p.lat.toFixed(2)},${p.lon.toFixed(2)}`;
  const uniq = [...new Map(points.map((p) => [key(p), p])).values()];
  const out = new Map<string, number>();
  for (let i = 0; i < uniq.length; i += 100) {
    const ch = uniq.slice(i, i + 100);
    const u = `https://api.open-meteo.com/v1/forecast?latitude=${ch.map((p) => p.lat.toFixed(3)).join(",")}&longitude=${ch.map((p) => p.lon.toFixed(3)).join(",")}&daily=et0_fao_evapotranspiration&forecast_days=1&timezone=Asia%2FDubai`;
    const r = await fetch(u);
    if (!r.ok) throw new Error("weather " + r.status);
    let j = await r.json();
    if (!Array.isArray(j)) j = [j];
    j.forEach((w: any, k: number) => out.set(key(ch[k]), w.daily.et0_fao_evapotranspiration[0] ?? 0));
  }
  return (p: { lat: number; lon: number }) => out.get(key(p)) ?? 0;
}

function plan(p: any, et: number) {
  if (p.mode === "time" && p.summer_min) {
    const r = Math.max(.15, Math.min(1.2, et / PEAK_ET));
    return { min: Math.max(1, Math.round(p.summer_min * r * (1 - (p.save_p || 0) / 100) * (1 + (Number(p.extra_p) || 0) / 100))), litres: null as number | null };
  }
  const c = CROPS[p.crop] || CROPS.palm;
  const lr = p.ec ? Math.min(0.4, Number(p.ec) / (2 * c.maxEce)) : 0;
  const need = et * c.kc * Number(p.qty) * c.per * (Number(p.age_f) || 1) / (EFF[p.method] || .9) / (1 - lr) * (1 + (Number(p.extra_p) || 0) / 100);
  const flow = Number(p.flow) || 10;
  return { min: Math.round(need / flow), litres: Math.round(need) };
}

function compose(f: any, getEt: (p: any) => number) {
  const T = (TXT as any)[f.lang] || TXT.ar;
  const plots = (f.plots || []).sort((a: any, b: any) => a.sort - b.sort);
  const lines: string[] = [], parts: string[] = [];
  let etShown = 0;
  for (const p of plots) {
    const et = getEt(p); etShown = et;
    const { min, litres } = plan(p, et);
    const label = [p.farm_name, p.plot_name].filter(Boolean).join(" · ") || "—";
    const v = min <= 0 ? T.none : `${nf(min)} ${T.min}${litres != null ? ` (${nf(litres)} ${T.L})` : ""}`;
    lines.push(`• ${label}: ${v}`);
    parts.push(`${label}: ${v}`);
  }
  const text = [T.hi(f.name, f.send_hour), T.head, ...lines, `${T.bestL}: ${T.best}.`, `${T.et}: ${etShown.toFixed(1)} mm`].join("\n");
  return { text, summary: parts.join(" · ").slice(0, 900), best: T.best };
}

async function sendWhatsApp(f: any, m: { text: string; summary: string; best: string }) {
  const token = Deno.env.get("WA_TOKEN"), phoneId = Deno.env.get("WA_PHONE_ID");
  if (!token || !phoneId) return { status: "preview", detail: "WhatsApp is not connected yet" };
  const to = f.phone.replace(/^\+/, "");
  const mode = Deno.env.get("WA_MODE") || "template";
  const payload = mode === "text"
    ? { messaging_product: "whatsapp", to, type: "text", text: { body: m.text } }
    : { messaging_product: "whatsapp", to, type: "template", template: { name: Deno.env.get("WA_TEMPLATE") || "nada_daily", language: { code: f.lang === "en" ? "en" : "ar" }, components: [{ type: "body", parameters: [{ type: "text", text: f.name || "-" }, { type: "text", text: m.summary || "-" }, { type: "text", text: m.best }] }] } };
  const r = await fetch(`https://graph.facebook.com/v21.0/${phoneId}/messages`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: JSON.stringify(payload) });
  const body = await r.text();
  return r.ok ? { status: "sent", detail: body.slice(0, 300) } : { status: "failed", detail: `${r.status} ${body.slice(0, 300)}` };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    let body: any = {};
    try { body = await req.json(); } catch { /* cron sends no body */ }
    const now = new Date();
    const hour = Number(new Intl.DateTimeFormat("en-GB", { hour: "numeric", hourCycle: "h23", timeZone: "Asia/Dubai" }).format(now));
    const today = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Dubai" }).format(now);
    const sel = "id,phone,name,lang,send_hour,active,plots(*)";
    let farmers: any[] = [];
    const kind = body.token ? "test" : "daily";
    if (body.token) {
      const { data, error } = await sb.from("farmers").select(sel).eq("token", body.token).limit(1);
      if (error) throw error;
      if (!data?.length) return json({ error: "unknown" }, 404);
      const { count } = await sb.from("outbox").select("id", { count: "exact", head: true }).eq("farmer_id", data[0].id).eq("day", today).eq("kind", "test");
      if ((count ?? 0) >= 5) return json({ error: "limit", message: "Up to 5 messages a day" }, 429);
      farmers = data;
    } else {
      const { data, error } = await sb.from("farmers").select(sel).eq("active", true).eq("send_hour", hour);
      if (error) throw error;
      const ids = (data || []).map((f: any) => f.id);
      const { data: done } = ids.length ? await sb.from("outbox").select("farmer_id").in("farmer_id", ids).eq("day", today).eq("kind", "daily") : { data: [] as any[] };
      const sentToday = new Set((done || []).map((d: any) => d.farmer_id));
      farmers = (data || []).filter((f: any) => !sentToday.has(f.id) && f.plots?.length);
    }
    if (!farmers.length) return json({ hour, sent: 0 });
    const getEt = await et0For(farmers.flatMap((f: any) => f.plots || []));
    const results = [];
    for (const f of farmers) {
      const m = compose(f, getEt);
      const r = await sendWhatsApp(f, m);
      await sb.from("outbox").insert({ farmer_id: f.id, body: m.text, status: r.status, detail: r.detail, day: today, kind });
      results.push({ status: r.status, text: body.token ? m.text : undefined });
    }
    return json({ hour, count: results.length, results });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});

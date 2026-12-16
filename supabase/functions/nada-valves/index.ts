// Nada: server-side control of every registered drip valve.
// Runs every 5 minutes (pg_cron).
//  1. Once a day (or after the farmer changes a setting) it reads today's evaporation (ET0) and rain
//     for each valve's farm from Open-Meteo and works out the litres and minutes that plot needs.
//  2. When a valve's start hour comes, it queues the "open" command with today's litres (nada_valves_dispatch).
// The valve box only carries out commands; it uses its last plan on its own only if it cannot reach Nada.
import { createClient } from "jsr:@supabase/supabase-js@2";

// crop factor, area per unit (m² per palm/tree, or per m²), and the soil salinity at which yield reaches zero (FAO 29)
const CROPS: Record<string, { kc: number; per: number; maxEce: number }> = {
  lawn: { kc: .65, per: 1, maxEce: 22.5 }, palm: { kc: .8, per: 20, maxEce: 31.8 },
  veg: { kc: .85, per: 1, maxEce: 12.6 }, tree: { kc: .7, per: 10, maxEce: 7.95 },
};
const EFF: Record<string, number> = { drip: .9, sprinkler: .7, hose: .5 };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

type Dev = { id: string; lat: number; lon: number; crop: string; qty: number; method: string; flow_lpm: number; ec: number | null; age_f: number | null; extra_p?: number | null };

export function plan(d: Dev, et0: number, rain: number) {
  const c = CROPS[d.crop] || CROPS.palm;
  const mm = Math.max(0, et0 * c.kc - 0.8 * rain);
  const lr = d.ec ? Math.min(0.4, Number(d.ec) / (2 * c.maxEce)) : 0;
  const litres = mm * Number(d.qty) * c.per * (Number(d.age_f) || 1) / (EFF[d.method] || .9) / (1 - lr) * (1 + (Number(d.extra_p) || 0) / 100); // age_f: young palms/trees need less; extra_p: farmer asked for more water
  const minutes = Math.min(180, litres / Number(d.flow_lpm));
  return { litres: Math.round(litres), minutes: Math.round(minutes * 10) / 10 };
}

async function weather(points: { lat: number; lon: number }[]) {
  const key = (p: { lat: number; lon: number }) => `${p.lat.toFixed(2)},${p.lon.toFixed(2)}`;
  const uniq = [...new Map(points.map((p) => [key(p), p])).values()];
  const out = new Map<string, { et0: number; rain: number }>();
  for (let i = 0; i < uniq.length; i += 100) {
    const ch = uniq.slice(i, i + 100);
    const u = `https://api.open-meteo.com/v1/forecast?latitude=${ch.map((p) => p.lat.toFixed(3)).join(",")}&longitude=${ch.map((p) => p.lon.toFixed(3)).join(",")}` +
      `&daily=et0_fao_evapotranspiration,precipitation_sum&forecast_days=1&timezone=Asia%2FDubai`;
    const r = await fetch(u);
    if (!r.ok) throw new Error("weather " + r.status);
    let j = await r.json();
    if (!Array.isArray(j)) j = [j];
    j.forEach((w: any, k: number) => out.set(key(ch[k]), { et0: Number(w.daily.et0_fao_evapotranspiration[0] ?? 0), rain: Number(w.daily.precipitation_sum[0] ?? 0) }));
  }
  return (p: { lat: number; lon: number }) => out.get(key(p));
}

Deno.serve(async () => {
  try {
    const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const today = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Dubai" }).format(new Date());

    // 1. today's plan for every paired valve that doesn't have one yet
    const { data: due, error } = await sb.from("devices")
      .select("id,lat,lon,crop,qty,method,flow_lpm,ec,age_f,extra_p,plan_day")
      .not("last_seen", "is", null)
      .or(`plan_day.is.null,plan_day.neq.${today}`);
    if (error) throw error;
    let planned = 0;
    if (due && due.length) {
      const wx = await weather(due);
      for (const d of due as Dev[]) {
        const w = wx(d);
        if (!w) continue;
        const p = plan(d, w.et0, w.rain);
        const { error: e2 } = await sb.from("devices").update({
          plan_day: today, plan_min: p.minutes, plan_l: p.litres, plan_et0: w.et0, plan_rain: w.rain, plan_at: new Date().toISOString(),
        }).eq("id", d.id);
        if (!e2) planned++;
      }
    }

    // 2. send "open" to every valve whose start hour has come
    const { data: sent, error: e3 } = await sb.rpc("nada_valves_dispatch");
    if (e3) throw e3;
    return json({ today, planned, ...sent });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});

// Nada: sends a phone notification (Web Push) for every new valve alert.
// Called by a database trigger when a row is added to device_alerts, with {"alert": <id>}.
// With an empty body it sends any alerts from the last hour that were not sent yet.
import { createClient } from "jsr:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const TXT: Record<string, Record<string, [string, string]>> = {
  en: {
    leak: ["💧 Water passing while the valve is closed", "The valve may not shut fully, or there is a leak before it."],
    lineleak: ["💧 Leak in the drip line", "More water than normal is flowing while watering. Walk the line and look for a broken pipe or dripper."],
    burst: ["💥 Burst pipe: valve closed", "Flow was far above normal, so Nada closed the valve. Check the pipes."],
    blockage: ["🧱 Drip line blocked", "Flow is below normal. Clean the filter and drippers, and check the pump."],
    nowater: ["🚫 No water reached the valve", "Check the pump or the well."],
    offline: ["📡 Valve offline", "Nada has not heard from the valve for a while. Check its power and connection."],
  },
  ar: {
    leak: ["💧 يمرّ ماء والصمام مغلق", "قد لا يُغلق الصمام جيداً، أو يوجد تسرّب قبله."],
    lineleak: ["💧 تسرّب في خط التنقيط", "يتدفق ماء أكثر من المعتاد أثناء الري. امشِ على الخط وابحث عن أنبوب أو نقّاط مكسور."],
    burst: ["💥 انفجار أنبوب: أُغلق الصمام", "التدفّق أعلى بكثير من المعتاد، فأغلق ندى الصمام. افحص الأنابيب."],
    blockage: ["🧱 انسداد في خط التنقيط", "التدفّق أقل من المعتاد. نظّف الفلتر والنقّاطات وتحقق من المضخة."],
    nowater: ["🚫 لم يصل ماء إلى الصمام", "تحقق من المضخة أو البئر."],
    offline: ["📡 الصمام غير متصل", "لم يتواصل الصمام مع ندى منذ فترة. تحقق من الكهرباء والاتصال."],
  },
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  try {
    const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const body = await req.json().catch(() => ({}));
    const { data: keys } = await sb.from("app_secrets").select("name,value").in("name", ["vapid_public", "vapid_private"]);
    const k = Object.fromEntries((keys || []).map((r: any) => [r.name, r.value]));
    if (!k.vapid_public || !k.vapid_private) return json({ error: "VAPID keys missing" }, 500);
    webpush.setVapidDetails("mailto:nada.liwa@example.com", k.vapid_public, k.vapid_private);

    let q = sb.from("device_alerts").select("id,kind,value,device,devices(name,owner)").is("notified_at", null);
    q = body.alert ? q.eq("id", body.alert) : q.gt("created_at", new Date(Date.now() - 3600e3).toISOString());
    const { data: alerts, error } = await q;
    if (error) throw error;
    let sent = 0, gone = 0;
    for (const a of (alerts || []) as any[]) {
      await sb.from("device_alerts").update({ notified_at: new Date().toISOString() }).eq("id", a.id);
      const { data: subs } = await sb.from("push_subs").select("id,endpoint,p256dh,auth,lang").eq("player", a.devices.owner);
      for (const s of (subs || []) as any[]) {
        const tx = (TXT[s.lang] || TXT.ar)[a.kind];
        if (!tx) continue;
        const payload = JSON.stringify({ title: `${tx[0]}${a.devices.name ? " · " + a.devices.name : ""}`, body: tx[1], tag: `nada-${a.kind}-${a.device}`, url: "./#today" });
        try {
          await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 6 * 3600, urgency: "high" });
          sent++;
        } catch (e: any) {
          if (e && (e.statusCode === 404 || e.statusCode === 410)) { await sb.from("push_subs").delete().eq("id", s.id); gone++; }
        }
      }
    }
    return json({ alerts: (alerts || []).length, sent, gone });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});

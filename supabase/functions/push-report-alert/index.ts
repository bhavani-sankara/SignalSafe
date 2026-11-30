// Called by a Database Webhook when a report is inserted (set it up once in
// the dashboard: Database → Webhooks → table `reports`, event INSERT, type
// "Supabase Edge Functions", function push-report-alert).
//
// For a weak / no-signal report, it asks who_to_alert_for_report() for the
// people with a saved trip near it and sends each phone a heads-up. Tokens
// FCM says are dead get deleted.
//
// Needs the FCM_SERVICE_ACCOUNT secret (the Firebase service-account JSON).
// Without it, it does nothing and says so.

import { reportAlert, send, type ServiceAccount } from "../_shared/fcm.ts";

const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

Deno.serve(async (req) => {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT");
  if (!raw) return reply({ skipped: "FCM_SERVICE_ACCOUNT not set" });
  const sa: ServiceAccount = JSON.parse(raw);

  const event = await req.json().catch(() => null);
  const report = event?.record;
  if (event?.type !== "INSERT" || !report?.id) return reply({ skipped: "not a new report" });
  if (!["weak", "none"].includes(report.level)) return reply({ skipped: "not news" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const headers = {
    apikey: key,
    Authorization: `Bearer ${key}`,
    "Content-Type": "application/json",
  };
  const who = await fetch(`${url}/rest/v1/rpc/who_to_alert_for_report`, {
    method: "POST",
    headers,
    body: JSON.stringify({ report: report.id }),
  });
  if (!who.ok) {
    console.error("who_to_alert", who.status, await who.text());
    return reply({ error: "lookup failed" }, 502);
  }
  const people: { token: string; trip_name: string }[] = await who.json();

  let sent = 0;
  const gone: string[] = [];
  for (const p of people) {
    const result = await send(sa, p.token, reportAlert(report, p.trip_name));
    if (result === "sent") sent++;
    if (result === "gone") gone.push(p.token);
  }
  if (gone.length) {
    await fetch(
      `${url}/rest/v1/device_tokens?token=in.(${gone.map((t) => `"${t}"`).join(",")})`,
      { method: "DELETE", headers },
    );
  }
  return reply({ sent, removed: gone.length });
});

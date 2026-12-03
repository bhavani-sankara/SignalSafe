// Called by a Database Webhook when a report is inserted (set it up once in
// the dashboard: Database → Webhooks → table `reports`, event INSERT, type
// "Supabase Edge Functions", function push-report-alert).
//
// For a fresh weak / no-signal report, it asks who_to_alert_for_report()
// for the people with a saved trip near it and sends each phone a heads-up.
// Tokens FCM says are dead get deleted.
//
// Only the webhook may call it, and it reads the report from the database,
// never from the request: see _shared/report_alert.ts.
//
// Needs the FCM_SERVICE_ACCOUNT secret (the Firebase service-account JSON).
// Without it, it does nothing and says so.

import { type ServiceAccount } from "../_shared/fcm.ts";
import { handleReportInsert, isTrustedCaller } from "../_shared/report_alert.ts";

const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

Deno.serve(async (req) => {
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (
    !isTrustedCaller(req.headers, {
      serviceKey,
      webhookSecret: Deno.env.get("PUSH_WEBHOOK_SECRET"),
    })
  ) {
    return reply({ error: "Not allowed" }, 401);
  }

  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT");
  if (!raw) return reply({ skipped: "FCM_SERVICE_ACCOUNT not set" });
  const sa: ServiceAccount = JSON.parse(raw);

  const event = await req.json().catch(() => null);
  const { status, body } = await handleReportInsert(event, {
    url: Deno.env.get("SUPABASE_URL")!,
    serviceKey,
    sa,
    fetch,
  });
  return reply(body, status);
});

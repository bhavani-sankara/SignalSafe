// The logic behind push-report-alert, kept apart from Deno.serve so it can
// be tested with plain Node (tool/test_report_alert.mjs).
//
// Security model. This function sends push notifications to strangers'
// phones, so it trusts nothing in the request except the report's id:
//   1. Only the database webhook may call it. The webhook sends the
//      service-role key; anyone else (including someone holding the app's
//      public key) gets 401.
//   2. Even then, the report's words and position are read back from the
//      database, never from the request body. A forged body can't put its
//      own text in a notification.
//   3. Each report alerts once, and only while it's fresh (15 minutes):
//      the function "claims" it by setting reports.alerted_at where it's
//      still empty. Replaying a webhook call can't spam anyone.

import { reportAlert, send, type ServiceAccount } from "./fcm.ts";

/** A report older than this is no longer news. */
export const freshForMinutes = 15;

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Compares secrets without leaking how much of them matched. */
export function sameSecret(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  }
  return diff === 0;
}

/**
 * True when the caller is our own database webhook: it sends the
 * service-role key as a Bearer token (Supabase does this for webhooks of
 * type "Supabase Edge Functions"). A webhook set up by hand can instead
 * send an `x-webhook-secret` header matching the PUSH_WEBHOOK_SECRET secret.
 */
export function isTrustedCaller(
  headers: Headers,
  env: { serviceKey?: string; webhookSecret?: string },
): boolean {
  const bearer = headers.get("authorization")?.replace(/^Bearer\s+/i, "") ??
    "";
  if (env.serviceKey && bearer && sameSecret(bearer, env.serviceKey)) {
    return true;
  }
  const secret = headers.get("x-webhook-secret") ?? "";
  return !!env.webhookSecret && !!secret &&
    sameSecret(secret, env.webhookSecret);
}

export type Deps = {
  url: string;
  serviceKey: string;
  sa: ServiceAccount;
  fetch: typeof fetch;
  send?: typeof send;
  now?: () => Date;
};

export type Outcome = { status: number; body: Record<string, unknown> };

/** Handles one "report inserted" webhook event. */
export async function handleReportInsert(
  event: unknown,
  deps: Deps,
): Promise<Outcome> {
  const e = event as { type?: string; record?: { id?: unknown } } | null;
  const id = e?.record?.id;
  if (e?.type !== "INSERT" || typeof id !== "string" || !uuid.test(id)) {
    return { status: 200, body: { skipped: "not a new report" } };
  }

  const headers = {
    apikey: deps.serviceKey,
    Authorization: `Bearer ${deps.serviceKey}`,
    "Content-Type": "application/json",
  };
  const now = (deps.now ?? (() => new Date()))();
  const since = new Date(now.getTime() - freshForMinutes * 60_000);

  // Claim the report: only a fresh, visible, weak/none report that hasn't
  // alerted yet. Everything we put in the push comes from this row.
  const claim = await deps.fetch(
    `${deps.url}/rest/v1/reports?id=eq.${id}&alerted_at=is.null` +
      `&hidden=is.false&level=in.(weak,none)` +
      `&created_at=gte.${encodeURIComponent(since.toISOString())}` +
      `&select=id,level,operator,tech,lat,lng`,
    {
      method: "PATCH",
      headers: { ...headers, Prefer: "return=representation" },
      body: JSON.stringify({ alerted_at: now.toISOString() }),
    },
  );
  if (!claim.ok) {
    console.error("claim", claim.status, await claim.text());
    return { status: 502, body: { error: "lookup failed" } };
  }
  const rows = await claim.json() as {
    id: string;
    level: string;
    operator: string;
    tech: string;
    lat: number;
    lng: number;
  }[];
  const report = rows[0];
  if (!report) {
    return {
      status: 200,
      body: { skipped: "not news, too old, hidden, or already alerted" },
    };
  }

  const who = await deps.fetch(`${deps.url}/rest/v1/rpc/who_to_alert_for_report`, {
    method: "POST",
    headers,
    body: JSON.stringify({ report: report.id }),
  });
  if (!who.ok) {
    console.error("who_to_alert", who.status, await who.text());
    return { status: 502, body: { error: "lookup failed" } };
  }
  const people: { token: string; trip_name: string }[] = await who.json();

  const push = deps.send ?? send;
  let sent = 0;
  const gone: string[] = [];
  for (const p of people) {
    const result = await push(deps.sa, p.token, reportAlert(report, p.trip_name));
    if (result === "sent") sent++;
    if (result === "gone") gone.push(p.token);
  }
  if (gone.length) {
    const list = gone.map((t) => `"${t.replaceAll('"', "")}"`).join(",");
    await deps.fetch(
      `${deps.url}/rest/v1/device_tokens?token=in.(${encodeURIComponent(list)})`,
      { method: "DELETE", headers },
    );
  }
  return { status: 200, body: { sent, removed: gone.length } };
}

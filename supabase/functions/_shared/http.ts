// Plumbing shared by the Edge Functions: CORS, JSON replies, and a small
// per-address speed limit so nobody can burn through the routing quota.

export const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function json(body: unknown, status = 200, extra: HeadersInit = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...cors,
      // Without a charset, some clients (PowerShell 5, for one) decode the
      // body as Latin-1 and garble non-English place names.
      "Content-Type": "application/json; charset=utf-8",
      ...extra,
    },
  });
}

const hits = new Map<string, number[]>();

/**
 * Best effort: allows [perMinute] calls per address per minute on this
 * server instance. Not bulletproof (instances don't share memory), but it
 * stops a runaway loop from eating the whole day's quota.
 */
export function tooMany(req: Request, perMinute: number): boolean {
  const who = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ??
    "unknown";
  const now = Date.now();
  const recent = (hits.get(who) ?? []).filter((t) => now - t < 60_000);
  recent.push(now);
  hits.set(who, recent);
  if (hits.size > 5000) hits.clear(); // never grow without bound
  return recent.length > perMinute;
}

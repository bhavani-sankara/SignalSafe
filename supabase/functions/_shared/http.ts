// Plumbing shared by the Edge Functions: CORS, JSON replies, the caller's
// address, and a quick per-address speed limit (see limits.ts for the real,
// shared limits).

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
 * The caller's IP address, as well as we can know it.
 *
 * Supabase sits behind Cloudflare, which sets `cf-connecting-ip` to the
 * address that actually connected. `x-forwarded-for` is NOT safe to read
 * from the front: a client can send its own, and the proxies append the
 * real address after it ("spoofed, 68.65.164.215"). So: Cloudflare's
 * header first, else the LAST x-forwarded-for entry (added by our own
 * proxy), else "unknown".
 */
export function clientIp(headers: Headers): string {
  const cf = headers.get("cf-connecting-ip")?.trim();
  if (cf) return cf.slice(0, 64);
  const xff = headers.get("x-forwarded-for");
  const last = xff?.split(",").map((s) => s.trim()).filter(Boolean).at(-1);
  return last ? last.slice(0, 64) : "unknown";
}

/**
 * First line of defence, free and instant: [perMinute] calls per address
 * per minute on this server instance. Instances don't share memory, so the
 * real limits are the shared ones in limits.ts.
 */
export function tooMany(req: Request, perMinute: number): boolean {
  const who = clientIp(req.headers);
  const now = Date.now();
  const recent = (hits.get(who) ?? []).filter((t) => now - t < 60_000);
  recent.push(now);
  hits.set(who, recent);
  if (hits.size > 5000) hits.clear(); // never grow without bound
  return recent.length > perMinute;
}

/**
 * Times the steps of one call and reports them in a Server-Timing header
 * ("limits;dur=118, provider;dur=342"), so tool/measure_speed.mjs can show
 * where the time goes. Durations only: nothing about the caller or query.
 */
export function stepTimer() {
  const steps: string[] = [];
  return {
    async time<T>(name: string, work: Promise<T> | (() => Promise<T>)): Promise<T> {
      const start = performance.now();
      try {
        return await (typeof work === "function" ? work() : work);
      } finally {
        steps.push(`${name};dur=${Math.round(performance.now() - start)}`);
      }
    },
    header(): Record<string, string> {
      return steps.length ? { "Server-Timing": steps.join(", ") } : {};
    },
  };
}

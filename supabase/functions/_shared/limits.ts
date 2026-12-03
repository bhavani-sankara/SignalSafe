// Shared rate limits and daily budgets for the Edge Functions.
//
// Counts live in Postgres (public.api_usage, via take_api_calls()), so every
// running copy of a function sees the same numbers. One round trip checks
// all the limits for a call.
//
// Two kinds of limit:
//   • Per caller (by IP address, see clientIp): a minute limit against
//     runaway loops, and a day limit so one address can't use the day up.
//   • Per upstream service, for everyone together: stays just under each
//     free plan's daily cap, so we never get blocked by the provider.
//
// If the database can't be reached, calls are allowed (the per-instance
// limit in http.ts still applies). Blocking every search because the
// counter is down would be worse than over-counting for a minute.

import { clientIp } from "./http.ts";

export type Check = { bucket: string; seconds: number; limit: number };

const MINUTE = 60;
const DAY = 86_400;

/** Free-plan daily caps, with headroom. */
export const budgets = {
  orsDirections: 1800, // openrouteservice: 2,000 directions a day
  orsMatrix: 450, // 500 matrix calls a day
  orsGeocode: 900, // 1,000 geocode calls a day
  geoapify: 2700, // Geoapify free: 3,000 requests a day
};

/** The per-caller part of a call's checks. */
export function callerChecks(
  fn: string,
  headers: Headers,
  perMinute: number,
  perDay: number,
): Check[] {
  const ip = clientIp(headers);
  return [
    { bucket: `${fn}:ip:${ip}:m`, seconds: MINUTE, limit: perMinute },
    { bucket: `${fn}:ip:${ip}:d`, seconds: DAY, limit: perDay },
  ];
}

/** An upstream service's shared daily budget. */
export function budget(name: string, perDay: number): Check {
  return { bucket: `budget:${name}`, seconds: DAY, limit: perDay };
}

export type Db = { url: string; key: string; fetch: typeof fetch };

export function dbFromEnv(): Db | null {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  return url && key ? { url, key, fetch } : null;
}

/**
 * Counts one call against [checks]. Returns the first check that's over its
 * limit, or null if the call may go ahead.
 */
export async function take(db: Db | null, checks: Check[]): Promise<Check | null> {
  if (!db || checks.length === 0) return null;
  try {
    const res = await db.fetch(`${db.url}/rest/v1/rpc/take_api_calls`, {
      method: "POST",
      headers: {
        apikey: db.key,
        Authorization: `Bearer ${db.key}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ checks }),
      signal: AbortSignal.timeout(2000),
    });
    if (!res.ok) {
      console.error("take_api_calls", res.status, await res.text());
      return null;
    }
    const over = await res.json();
    return typeof over === "number" ? checks[over] ?? null : null;
  } catch (e) {
    console.error("take_api_calls unreachable", e);
    return null;
  }
}

/** What to tell the app when a limit is hit. */
export function limitMessage(over: Check): string {
  return over.bucket.startsWith("budget:")
    ? "This service is busy for today. Try again later."
    : "Too many requests. Wait a minute and try again.";
}

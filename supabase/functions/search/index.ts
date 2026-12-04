// POST /functions/v1/search
//   { "q": "srisail", "lat": 17.44, "lng": 78.35, "limit": 8, "lang": "en" }
// → { "places": [{ id, name, subtitle, category, lat, lng }], "source": "..." }
//
// Type-as-you-go place search. Works in any country; results near the
// person rank first when the app sends where they are.
//
// 1. Geoapify autocomplete (free plan: 3,000 requests a day, commercial use
//    allowed with attribution). Secret: GEOAPIFY_API_KEY.
// 2. If Geoapify is down, refuses us, or the day's quota is used up:
//    OpenRouteService's geocoder, with the ORS_API_KEY routing already uses.
//
// Both are separate services with their own free plans. Never spread calls
// over several accounts of the same service to dodge a limit: their terms
// forbid it and they ban for it.
//
// `source` says who answered, so the app can show the right credit line.
// (We moved off the public Photon server on 2026-12-01: it answered our
// server with 403 Forbidden, and its README says heavy users get banned.)

import { cors, json, stepTimer, tooMany } from "../_shared/http.ts";
import {
  budget,
  budgets,
  callerChecks,
  type Check,
  dbFromEnv,
  limitMessage,
  take,
} from "../_shared/limits.ts";
import {
  nearFirst,
  type PlaceHit,
  placesFromGeoapify,
  placesFromPelias,
  wantsJoinedRetry,
  withJoined,
} from "../_shared/shape.ts";

const GEOAPIFY = Deno.env.get("GEOAPIFY_URL") ?? "https://api.geoapify.com";
// openrouteservice's geocoder (Pelias) moved from
// api.openrouteservice.org/geocode to api.heigit.org/pelias/v1 (the old
// host answers 410 Gone since 2026-11). Same API key as routing.
const PELIAS = Deno.env.get("PELIAS_URL") ?? "https://api.heigit.org/pelias";

type Ask = {
  q: string;
  limit: number;
  lat?: number;
  lng?: number;
  lang?: string;
};

async function geoapify(a: Ask): Promise<PlaceHit[]> {
  const key = Deno.env.get("GEOAPIFY_API_KEY");
  if (!key) throw new Error("GEOAPIFY_API_KEY not set");
  const url = new URL(`${GEOAPIFY}/v1/geocode/autocomplete`);
  url.searchParams.set("text", a.q);
  url.searchParams.set("limit", String(a.limit));
  url.searchParams.set("format", "json");
  if (a.lat !== undefined && a.lng !== undefined) {
    // Ranking only: places elsewhere still show, nearer ones first.
    url.searchParams.set("bias", `proximity:${a.lng},${a.lat}`);
  }
  if (a.lang && /^[a-z]{2}$/.test(a.lang)) url.searchParams.set("lang", a.lang);
  url.searchParams.set("apiKey", key);
  const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
  if (!res.ok) {
    throw new Error(`Geoapify ${res.status}: ${(await res.text()).slice(0, 200)}`);
  }
  return placesFromGeoapify(await res.json());
}

async function openRouteService(a: Ask): Promise<PlaceHit[]> {
  const key = Deno.env.get("ORS_API_KEY");
  if (!key) throw new Error("ORS_API_KEY not set");
  const url = new URL(`${PELIAS}/v1/autocomplete`);
  url.searchParams.set("text", a.q);
  url.searchParams.set("size", String(a.limit));
  if (a.lat !== undefined && a.lng !== undefined) {
    url.searchParams.set("focus.point.lat", String(a.lat));
    url.searchParams.set("focus.point.lon", String(a.lng));
  }
  if (a.lang && /^[a-z]{2}$/.test(a.lang)) url.searchParams.set("lang", a.lang);
  url.searchParams.set("api_key", key);
  const res = await fetch(url, { signal: AbortSignal.timeout(6000) });
  if (!res.ok) {
    throw new Error(`ORS ${res.status}: ${(await res.text()).slice(0, 200)}`);
  }
  return placesFromPelias(await res.json());
}

// Each source spends its own daily budget.
const sources = [
  ["Geoapify", geoapify, budget("geoapify", budgets.geoapify)],
  ["openrouteservice", openRouteService, budget("ors-geocode", budgets.orsGeocode)],
] as const;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  if (tooMany(req, 90)) return json({ error: "Too many requests" }, 429);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Send JSON" }, 400);
  }
  const q = typeof body.q === "string" ? body.q.trim().slice(0, 120) : "";
  if (q.length < 2) return json({ places: [] });

  const ask: Ask = {
    q,
    limit: Math.min(Math.max(Number(body.limit) || 8, 1), 15),
    lang: typeof body.lang === "string" ? body.lang : undefined,
  };
  const { lat, lng } = body;
  if (
    typeof lat === "number" && typeof lng === "number" &&
    Math.abs(lat) <= 90 && Math.abs(lng) <= 180
  ) {
    ask.lat = lat;
    ask.lng = lng;
  }

  // Shared limits: typing makes many calls, so 90 a minute and 2,000 a day
  // per address. Counted together with the first source's budget, in one
  // round trip.
  const db = dbFromEnv();
  const t = stepTimer();
  const caller = callerChecks("search", req.headers, 90, 2000);
  let over: Check | null = await t.time(
    "limits",
    take(db, [...caller, sources[0][2]]),
  );
  if (over && caller.includes(over)) {
    return json({ error: limitMessage(over) }, 429, t.header());
  }

  for (const [i, [name, search, quota]] of sources.entries()) {
    // Out of today's budget for this source: try the next one.
    if (i > 0) over = await t.time("limits", take(db, [quota]));
    if (over) {
      console.error(`${name}: daily budget used up`);
      continue;
    }
    try {
      const near = ask.lat !== undefined && ask.lng !== undefined
        ? { lat: ask.lat, lng: ask.lng }
        : undefined;
      let places = await t.time(name, search(ask));
      // "sri sailam" → also try "srisailam" (see wantsJoinedRetry). One
      // more call from the same budget, only when the first found nothing
      // useful; if it fails or the budget's gone, the first answer stands.
      if (wantsJoinedRetry(ask.q, places, near)) {
        const spent = await t.time("limits", take(db, [quota]));
        if (!spent) {
          try {
            const joined = await t.time(
              `${name}-joined`,
              search({ ...ask, q: ask.q.replace(/\s+/g, "") }),
            );
            places = withJoined(places, joined, ask.q, near, ask.limit);
          } catch (e) {
            console.error(`${name} retry failed:`, String(e).slice(0, 300));
          }
        }
      }
      places = nearFirst(places, near);
      return json({ places, source: name }, 200, t.header());
    } catch (e) {
      // Never log the query itself: it can be someone's home address.
      console.error(`${name} search failed:`, String(e).slice(0, 300));
    }
  }
  return over
    ? json({ error: limitMessage(over) }, 429, t.header())
    : json({ error: "Search unavailable" }, 502, t.header());
});

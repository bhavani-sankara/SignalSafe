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

import { cors, json, tooMany } from "../_shared/http.ts";
import { type PlaceHit, placesFromGeoapify, placesFromPelias } from
  "../_shared/shape.ts";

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

const sources = [
  ["Geoapify", geoapify],
  ["openrouteservice", openRouteService],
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

  for (const [name, search] of sources) {
    try {
      const places = await search(ask);
      return json({ places, source: name });
    } catch (e) {
      // Never log the query itself: it can be someone's home address.
      console.error(`${name} search failed:`, String(e).slice(0, 300));
    }
  }
  return json({ error: "Search unavailable" }, 502);
});

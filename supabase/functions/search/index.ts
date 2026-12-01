// POST /functions/v1/search
//   { "q": "srisail", "lat": 17.44, "lng": 78.35, "limit": 8, "lang": "en" }
// → { "places": [{ id, name, subtitle, category, lat, lng }] }
//
// Type-as-you-go place search. Works in any country, and results near the
// person rank first when the app sends where they are.
//
// 1. Photon (free, built on OpenStreetMap). Set PHOTON_URL to a self-hosted
//    Photon later to drop the public server's limits.
// 2. If Photon is down, slow or refuses us, OpenRouteService's geocoder,
//    with the ORS_API_KEY the route function already uses.
// Either way the app gets the same shape back.

import { json, cors, tooMany } from "../_shared/http.ts";
import { type PlaceHit, placesFromPelias, placesFromPhoton } from
  "../_shared/shape.ts";

const PHOTON = Deno.env.get("PHOTON_URL") ?? "https://photon.komoot.io";
const ORS = Deno.env.get("ORS_URL") ?? "https://api.openrouteservice.org";

type Ask = { q: string; limit: number; lat?: number; lng?: number; lang?: string };

async function photon(a: Ask): Promise<PlaceHit[]> {
  const url = new URL(`${PHOTON}/api/`);
  url.searchParams.set("q", a.q);
  url.searchParams.set("limit", String(a.limit));
  if (a.lat !== undefined && a.lng !== undefined) {
    url.searchParams.set("lat", String(a.lat));
    url.searchParams.set("lon", String(a.lng));
    url.searchParams.set("location_bias_scale", "0.3");
  }
  // Photon speaks a few languages; anything else falls back to local names.
  if (a.lang && ["en", "de", "fr"].includes(a.lang)) {
    url.searchParams.set("lang", a.lang);
  }
  const res = await fetch(url, {
    headers: { "User-Agent": "SignalSafe/1.0 (place search)" },
    signal: AbortSignal.timeout(4000),
  });
  if (!res.ok) throw new Error(`Photon ${res.status}: ${await res.text()}`);
  return placesFromPhoton(await res.json());
}

async function openRouteService(a: Ask): Promise<PlaceHit[]> {
  const key = Deno.env.get("ORS_API_KEY");
  if (!key) throw new Error("ORS_API_KEY not set");
  const url = new URL(`${ORS}/geocode/autocomplete`);
  url.searchParams.set("api_key", key);
  url.searchParams.set("text", a.q);
  url.searchParams.set("size", String(a.limit));
  if (a.lat !== undefined && a.lng !== undefined) {
    url.searchParams.set("focus.point.lat", String(a.lat));
    url.searchParams.set("focus.point.lon", String(a.lng));
  }
  if (a.lang) url.searchParams.set("lang", a.lang);
  const res = await fetch(url, { signal: AbortSignal.timeout(6000) });
  if (!res.ok) throw new Error(`ORS ${res.status}: ${await res.text()}`);
  return placesFromPelias(await res.json());
}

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
  if (typeof lat === "number" && typeof lng === "number") {
    ask.lat = lat;
    ask.lng = lng;
  }

  for (const [name, source] of [
    ["Photon", photon],
    ["OpenRouteService", openRouteService],
  ] as const) {
    try {
      const places = await source(ask);
      return json({ places, source: name }, 200, {
        "Cache-Control": "public, max-age=3600",
      });
    } catch (e) {
      console.error(`${name} search failed:`, String(e).slice(0, 300));
    }
  }
  return json({ error: "Search unavailable" }, 502);
});

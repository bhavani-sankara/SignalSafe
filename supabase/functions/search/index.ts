// POST /functions/v1/search
//   { "q": "srisail", "lat": 17.44, "lng": 78.35, "limit": 8, "lang": "en" }
// → { "places": [{ id, name, subtitle, category, lat, lng }] }
//
// Type-as-you-go place search through Photon (free, built on OpenStreetMap).
// Works in any country. Results near the person rank first when the app
// sends where they are. Set PHOTON_URL to a self-hosted Photon later to drop
// the public server's limits; the app doesn't change.

import { json, cors, tooMany } from "../_shared/http.ts";
import { placesFromPhoton } from "../_shared/shape.ts";

const PHOTON = Deno.env.get("PHOTON_URL") ?? "https://photon.komoot.io";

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

  const url = new URL(`${PHOTON}/api/`);
  url.searchParams.set("q", q);
  const limit = Math.min(Math.max(Number(body.limit) || 8, 1), 15);
  url.searchParams.set("limit", String(limit));
  if (typeof body.lat === "number" && typeof body.lng === "number") {
    url.searchParams.set("lat", String(body.lat));
    url.searchParams.set("lon", String(body.lng));
    url.searchParams.set("location_bias_scale", "0.3");
  }
  // Photon speaks a few languages; anything else falls back to local names.
  if (typeof body.lang === "string" && ["en", "de", "fr"].includes(body.lang)) {
    url.searchParams.set("lang", body.lang);
  }

  try {
    const res = await fetch(url, {
      headers: { "User-Agent": "SignalSafe/1.0 (place search)" },
    });
    if (!res.ok) {
      console.error("Photon", res.status, await res.text());
      return json({ error: "Search unavailable" }, 502);
    }
    const places = placesFromPhoton(await res.json());
    return json({ places }, 200, { "Cache-Control": "public, max-age=3600" });
  } catch (e) {
    console.error("Photon unreachable", e);
    return json({ error: "Search unavailable" }, 502);
  }
});

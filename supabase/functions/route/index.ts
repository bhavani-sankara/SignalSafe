// POST /functions/v1/route
//   { "from": {"lat":17.44,"lng":78.35}, "to": {"lat":16.07,"lng":78.87},
//     "mode": "car" | "bike", "alternatives": true }
// → { "routes": [{ distanceKm, durationMin, points: [[lat,lng],…], steps }] }
//
// Asks OpenRouteService for real road routes. The ORS key lives in this
// function's secrets (ORS_API_KEY), never in the app. Routes come back as
// plain lines: colouring them by signal is the signal provider's job.

import { json, cors, tooMany } from "../_shared/http.ts";
import { isPoint, routesFromOrs } from "../_shared/shape.ts";

// HeiGIT moved openrouteservice from api.openrouteservice.org to
// api.heigit.org/openrouteservice (the old host answers 410 Gone since
// 2026-11). Same API key. ORS_URL overrides it, e.g. for self-hosting.
const ORS = Deno.env.get("ORS_URL") ??
  "https://api.heigit.org/openrouteservice";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  if (tooMany(req, 20)) return json({ error: "Too many requests" }, 429);

  const key = Deno.env.get("ORS_API_KEY");
  if (!key) return json({ error: "Routing isn't set up yet" }, 503);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Send JSON" }, 400);
  }
  const { from, to } = body;
  if (!isPoint(from) || !isPoint(to)) {
    return json({ error: "from and to need lat and lng" }, 400);
  }
  const profile = body.mode === "bike" ? "cycling-regular" : "driving-car";

  const ask = (alternatives: boolean) =>
    fetch(`${ORS}/v2/directions/${profile}/geojson`, {
      method: "POST",
      headers: { Authorization: key, "Content-Type": "application/json" },
      body: JSON.stringify({
        coordinates: [[from.lng, from.lat], [to.lng, to.lat]],
        instructions: true,
        ...(alternatives
          ? {
            alternative_routes: {
              target_count: 3,
              share_factor: 0.6,
              weight_factor: 1.6,
            },
          }
          : {}),
      }),
    });

  try {
    let res = await ask(body.alternatives !== false);
    // ORS only offers alternatives for trips under ~100 km. Longer trips get
    // an error, so ask again for just the one best route.
    if (!res.ok && body.alternatives !== false) res = await ask(false);
    if (!res.ok) {
      console.error("ORS", res.status, await res.text());
      return json({ error: "No route found" }, res.status === 404 ? 404 : 502);
    }
    const routes = routesFromOrs(await res.json());
    return json({ routes }, 200, { "Cache-Control": "private, max-age=600" });
  } catch (e) {
    console.error("ORS unreachable", e);
    return json({ error: "Routing service unreachable" }, 502);
  }
});

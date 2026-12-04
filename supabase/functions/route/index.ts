// POST /functions/v1/route
//   { "from": {"lat":17.44,"lng":78.35}, "to": {"lat":16.07,"lng":78.87},
//     "mode": "car" | "bike", "alternatives": true }
// → { "routes": [{ distanceKm, durationMin, points: [[lat,lng],…], steps }] }
//
// Asks OpenRouteService for real road routes. The ORS key lives in this
// function's secrets (ORS_API_KEY), never in the app. Routes come back as
// plain lines: colouring them by signal is the signal provider's job.

import { json, cors, stepTimer, tooMany } from "../_shared/http.ts";
import {
  budget,
  budgets,
  callerChecks,
  dbFromEnv,
  limitMessage,
  take,
} from "../_shared/limits.ts";
import { isPoint, routesFromOrs, straightKm } from "../_shared/shape.ts";

// HeiGIT moved openrouteservice from api.openrouteservice.org to
// api.heigit.org/openrouteservice (the old host answers 410 Gone since
// 2026-11). Same API key. ORS_URL overrides it, e.g. for self-hosting.
const ORS = Deno.env.get("ORS_URL") ??
  "https://api.heigit.org/openrouteservice";

// openrouteservice refuses alternative routes when the straight-line distance
// between the points is over its limit (100 km on HeiGIT's public server; see
// checkAlternativeRoutesDistance in ORS's RoutingService.java). Asking anyway
// costs a wasted call from the daily quota, so we don't. A self-hosted ORS
// can raise the limit: set ORS_ALTERNATIVES_MAX_KM to match.
const ALTERNATIVES_MAX_KM = Number(Deno.env.get("ORS_ALTERNATIVES_MAX_KM")) ||
  100;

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

  // Shared limits: 20 a minute and 300 a day per address, and the day's
  // openrouteservice budget for everyone.
  const t = stepTimer();
  const over = await t.time(
    "limits",
    take(dbFromEnv(), [
      ...callerChecks("route", req.headers, 20, 300),
      budget("ors-directions", budgets.orsDirections),
    ]),
  );
  if (over) return json({ error: limitMessage(over) }, 429, t.header());

  const wantAlternatives = body.alternatives !== false &&
    straightKm(from, to) <= ALTERNATIVES_MAX_KM;

  try {
    let res = await t.time("openrouteservice", ask(wantAlternatives));
    // Safety net if the limit changes on their side: a 400 that only came
    // from the alternatives option gets one retry without it. Other errors
    // (quota, bad key, server down) would fail the same way again.
    if (res.status === 400 && wantAlternatives) {
      console.error("ORS refused alternatives:", (await res.text()).slice(0, 300));
      res = await t.time("openrouteservice-retry", ask(false));
    }
    if (!res.ok) {
      const detail = (await res.text()).slice(0, 300);
      if (res.status === 429) {
        // The day's or minute's quota is used up. Say so in the logs plainly,
        // so it isn't mistaken for an outage.
        console.error("ORS quota used up (429):", detail);
        return json({ error: "Routing is busy" }, 503, { "Retry-After": "60" });
      }
      console.error("ORS", res.status, detail);
      return json({ error: "No route found" }, res.status === 404 ? 404 : 502);
    }
    const routes = await t.time(
      "shape",
      async () =>
        routesFromOrs(await res.json(), 400, {
          driving: profile === "driving-car",
        }),
    );
    return json({ routes }, 200, {
      "Cache-Control": "private, max-age=600",
      ...t.header(),
    });
  } catch (e) {
    console.error("ORS unreachable", e);
    return json({ error: "Routing service unreachable" }, 502);
  }
});

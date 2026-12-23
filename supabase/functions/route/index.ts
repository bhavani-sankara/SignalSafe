// POST /functions/v1/route
//   { "from": {"lat":17.44,"lng":78.35}, "to": {"lat":16.07,"lng":78.87},
//     "mode": "car" | "bicycle" | "motorcycle" | "scooter" | "transit", "alternatives": true }
// → { "routes": [{ distanceKm, durationMin, points: [[lat,lng],…], steps }] }
//
// Asks OpenRouteService for real road routes. The ORS key lives in this
// function's secrets (ORS_API_KEY), never in the app. Routes come back as
// plain lines: colouring them by signal is the signal provider's job.

import { fromGeoapify, routingUrl, transitPreview } from "./fallback.ts";
import { json, cors, stepTimer, tooMany } from "../_shared/http.ts";
import {
  budget,
  budgets,
  callerChecks,
  dbFromEnv,
  limitMessage,
  take,
} from "../_shared/limits.ts";
import { isPoint, routeOptions, routesFromOrs, straightKm } from "../_shared/shape.ts";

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
  const backup = Deno.env.get("GEOAPIFY_API_KEY");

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
  const settings = routeOptions(body.stops, body.avoid);
  if (!settings) return json({ error: "Invalid stops or avoidance options" }, 400);
  // Legacy "bike" meant pedal cycle. Never send a motorbike to that profile.
  const mode = body.mode === "bike" ? "bicycle" : body.mode === undefined ? "car" : body.mode;
  if (mode !== "car" && mode !== "bicycle" && mode !== "motorcycle" &&
      mode !== "scooter" && mode !== "transit") return json({error: "Invalid mode"}, 400);
  const avoid = settings.options?.avoid_features ?? [];
  if ((mode !== "car" && avoid.some(x => x !== "ferries")) ||
      (mode === "transit" && (avoid.length || settings.via.length))) {
    return json({error: "Unsupported options for this mode"}, 400);
  }
  const profile = mode === "bicycle" ? "cycling-regular" : mode === "car" ? "driving-car" : null;

  const primaryDeadline = AbortSignal.timeout(6500);
  const ask = (key: string, alternatives: boolean) =>
    fetch(`${ORS}/v2/directions/${profile}/geojson`, {
      method: "POST",
      signal: primaryDeadline,
      headers: { Authorization: key, "Content-Type": "application/json" },
      body: JSON.stringify({
        coordinates: [[from.lng, from.lat], ...settings.via, [to.lng, to.lat]],
        options: settings.options,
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
      ...(key && profile ? [budget("ors-directions", budgets.orsDirections)] : []),
    ]),
  );
  if (over && !over.bucket.startsWith("budget:")) {
    return json({ error: limitMessage(over) }, 429, t.header());
  }

  const geoapify = async () => {
    const unavailable = () => json({error:"Routing service unreachable"},502,t.header());
    if (!backup) return unavailable();
    const stops = [[from.lng,from.lat], ...settings.via, [to.lng,to.lat]];
    const credits=(stops.length-1)*(avoid.length ? 2 : 1)+avoid.length;
    const reserve=(n:number)=>take(dbFromEnv(),Array.from({length:n},()=>budget("geoapify",budgets.geoapify)));
    try {
      const url=routingUrl(Deno.env.get("GEOAPIFY_URL") ?? "https://api.geoapify.com",
        backup,stops,mode,avoid);
      if (await reserve(credits)) return json({error:"Routing is busy"},503,t.header());
      const signal = AbortSignal.timeout(8500);
      const query = (name: string) => t.time(name,fetch(url,{signal,redirect:"error"}));
      const res = await query("geoapify");
      if (mode === "transit") {
        // Scheduled services are unavailable in many cities. Try mapped
        // public transport only on a coverage miss, never on quota errors.
        const preview = async (response: Response) => {
          if ([400, 404, 422].includes(response.status)) return null;
          if (!response.ok) throw Error("Transit provider unavailable");
          const data = await response.json();
          const extra = Math.floor(data.features?.[0]?.properties?.distance / 500000);
          if (extra > 0) await reserve(Math.min(100, extra));
          return transitPreview(data);
        };
        let itinerary = await preview(res);
        const estimated = !itinerary;
        if (estimated) {
          if (await reserve(1)) return json({error:"Routing is busy"},503,t.header());
          url.searchParams.set("mode", "approximated_transit");
          itinerary = await preview(await query("estimated-transit"));
        }
        return json({mode, itinerary: itinerary && {...itinerary, estimated}}, 200,
          {...t.header(), "Cache-Control":"no-store"});
      }
      if (!res.ok) {
        console.warn("Geoapify routing HTTP",res.status);
        return res.status===429 ? json({error:"Routing is busy"},503,t.header()) : unavailable();
      }
      const data = await res.json();
      const reply=fromGeoapify(data,stops,avoid);
      const extra=Math.floor(reply.routes[0].distanceKm/500);
      if (extra) await reserve(Math.min(100,extra));
      return json({...reply, mode},200,{...t.header(),"Cache-Control":"private, max-age=600"});
    } catch (err) {
      // Fetch exceptions may include the full URL with credentials and waypoints.
      console.warn("Geoapify routing failed",err instanceof Error ? err.name : "unknown");
      return unavailable();
    }
  };
  if (over || !key || !profile) return geoapify();

  const wantAlternatives = settings.via.length === 0 && body.alternatives !== false &&
    straightKm(from, to) <= ALTERNATIVES_MAX_KM;

  try {
    let res = await t.time("openrouteservice", ask(key, wantAlternatives));
    // Safety net if the limit changes on their side: a 400 that only came
    // from the alternatives option gets one retry without it. Other errors
    // (quota, bad key, server down) would fail the same way again.
    if (res.status === 400 && wantAlternatives) {
      console.warn("ORS refused alternatives");
      if (await take(dbFromEnv(),[budget("ors-directions",budgets.orsDirections)])) return geoapify();
      res = await t.time("openrouteservice-retry", ask(key, false));
    }
    if (!res.ok) {
      if (res.status >= 500 || [401,403,408,410,429].includes(res.status)) return geoapify();
      console.error("ORS", res.status);
      return json({ error: "No route found" }, res.status === 404 ? 404 : 502);
    }
    const geo = await res.json();
    const routes = await t.time("shape", async () => routesFromOrs(geo));
    if (!routes.length || routes.some(r=>r.points.length<2 || r.distanceKm<=0)) return geoapify();
    const feature = geo.features?.[0];
    const indices = feature?.properties?.way_points ?? [];
    const snapped = settings.via.length
      ? indices.slice(1, -1).map((i: number) => {
        const [lng, lat] = feature.geometry.coordinates[i];
        return { lat, lng };
      }) : [];
    if (snapped.length !== settings.via.length) {
      return json({ error: "Could not confirm all stops" }, 502);
    }
    return json({ mode, routes, snapped, routeOptionsVersion: 1, provider: "openrouteservice" }, 200, {
      "Cache-Control": "private, max-age=600",
      ...t.header(),
    });
  } catch (e) {
    console.warn("ORS unreachable", e instanceof Error ? e.name : "unknown");
    return geoapify();
  }
});

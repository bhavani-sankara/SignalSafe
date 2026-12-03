// POST /functions/v1/nearest-help
//   { "lat": 16.39, "lng": 78.76, "kinds": ["hospital"], "max": 5 }
// → { "byRoad": true, "help": [{ id, kind, name, subtitle, lat, lng,
//      distance_m, roadKm, driveMin }] }
//
// "Nearest" by road, not as the crow flies: a hospital 3 km away across a
// river can be 25 minutes by road. Takes the 10 closest help points from the
// database, asks OpenRouteService's matrix for the drive time to each in one
// call, and returns the fastest first. If routing is unavailable it still
// answers, in straight-line order, with byRoad: false.

import { cors, json, tooMany } from "../_shared/http.ts";
import {
  budget,
  budgets,
  callerChecks,
  dbFromEnv,
  take,
} from "../_shared/limits.ts";
import { type HelpPoint, isPoint, rankByRoad } from "../_shared/shape.ts";

// HeiGIT moved openrouteservice from api.openrouteservice.org to
// api.heigit.org/openrouteservice (the old host answers 410 Gone since
// 2026-11). Same API key. ORS_URL overrides it, e.g. for self-hosting.
const ORS = Deno.env.get("ORS_URL") ??
  "https://api.heigit.org/openrouteservice";
const KINDS = ["hospital", "police", "fuel", "mechanic", "pharmacy"];

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  if (tooMany(req, 30)) return json({ error: "Too many requests" }, 429);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Send JSON" }, 400);
  }
  if (!isPoint(body)) return json({ error: "Send lat and lng" }, 400);
  const here = { lat: body.lat as number, lng: body.lng as number };
  const kinds = Array.isArray(body.kinds)
    ? body.kinds.filter((k) => KINDS.includes(k as string))
    : KINDS;
  const max = Math.min(Math.max(Number(body.max) || 5, 1), 10);

  // 1. The closest candidates, from our own table.
  const url = Deno.env.get("SUPABASE_URL")!;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ??
    Deno.env.get("SUPABASE_ANON_KEY")!;
  const res = await fetch(`${url}/rest/v1/rpc/nearest_pois`, {
    method: "POST",
    headers: {
      apikey: key,
      Authorization: `Bearer ${key}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      lat: here.lat,
      lng: here.lng,
      kinds,
      max_km: 60,
      max_rows: 10,
    }),
  });
  if (!res.ok) {
    console.error("nearest_pois", res.status, await res.text());
    return json({ error: "Help points unavailable" }, 502);
  }
  const points: HelpPoint[] = await res.json();
  if (points.length === 0) return json({ byRoad: false, help: [] });

  // 2. Drive times to all of them in one matrix call.
  let matrix = null;
  // This answers SOS, so a limit never refuses it: past a limit it just
  // skips the drive-time lookup and answers in straight-line order.
  const orsKey = Deno.env.get("ORS_API_KEY");
  const over = orsKey
    ? await take(dbFromEnv(), [
      ...callerChecks("nearest-help", req.headers, 30, 500),
      budget("ors-matrix", budgets.orsMatrix),
    ])
    : null;
  if (over) console.error("nearest-help: over", over.bucket.split(":")[0]);
  if (orsKey && !over) {
    try {
      const m = await fetch(`${ORS}/v2/matrix/driving-car`, {
        method: "POST",
        headers: { Authorization: orsKey, "Content-Type": "application/json" },
        body: JSON.stringify({
          locations: [
            [here.lng, here.lat],
            ...points.map((p) => [p.lng, p.lat]),
          ],
          sources: [0],
          destinations: points.map((_, i) => i + 1),
          metrics: ["duration", "distance"],
        }),
      });
      if (m.ok) matrix = await m.json();
      else console.error("ORS matrix", m.status, await m.text());
    } catch (e) {
      console.error("ORS matrix unreachable", e);
    }
  }

  return json({
    byRoad: matrix !== null,
    help: rankByRoad(points, matrix).slice(0, max),
  });
});

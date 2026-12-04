// Small pure helpers shared by the Edge Functions. No network, no Deno APIs,
// so they can be tested with plain Node (see tool/test_functions.mjs).

export type LatLng = { lat: number; lng: number };

/**
 * Straight-line distance in km between two points, the way openrouteservice
 * measures it before routing (great-circle, Earth radius 6371 km).
 */
export function straightKm(a: LatLng, b: LatLng): number {
  const rad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * rad;
  const dLng = (b.lng - a.lng) * rad;
  const h = Math.sin(dLat / 2) ** 2 +
    Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLng / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** True when [p] is a real point on Earth. */
export function isPoint(p: unknown): p is LatLng {
  if (typeof p !== "object" || p === null) return false;
  const { lat, lng } = p as Record<string, unknown>;
  return (
    typeof lat === "number" && typeof lng === "number" &&
    lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
  );
}

/**
 * Keeps at most [max] points of a line, always keeping the first and last.
 * Long routes come back with thousands of points; the phone only needs
 * enough to draw a smooth line, and every byte counts on one bar of signal.
 */
export function thin<T>(points: T[], max: number): T[] {
  if (points.length <= max) return points;
  const step = (points.length - 1) / (max - 1);
  const out: T[] = [];
  for (let i = 0; i < max; i++) out.push(points[Math.round(i * step)]);
  return out;
}

/** Rounds to 5 decimals (about 1 m). Shorter numbers, smaller replies. */
export const round5 = (n: number) => Math.round(n * 1e5) / 1e5;

// ── OpenRouteService → our route shape ──────────────────────────────────────

/**
 * A realistic drive time in minutes, from openrouteservice's distance and
 * time. ORS assumes empty roads at the speed limit, so in India its times
 * came out roughly half of what people actually take. Calibrated
 * 2026-12-04 against Google Maps (car, leaving at 2 PM on a weekday) for six
 * trips from Gachibowli, Hyderabad:
 *
 *   trip              ORS avg   ORS    Google   ratio
 *   Inorbit Mall      39 km/h    9 m     21 m   2.33
 *   Charminar         43 km/h   29 m     61 m   2.10
 *   Secunderabad stn  42 km/h   30 m     59 m   1.97
 *   Airport (ORR)     75 km/h   26 m     43 m   1.65
 *   Warangal          87 km/h  147 m    212 m   1.44
 *   Srisailam         83 km/h  162 m    282 m   1.74
 *
 * The slower ORS thinks the trip is (city streets), the more it's off. So:
 * ×2.1 up to 45 km/h on average, ×1.55 from 80 km/h (highways), and a
 * straight line between. That lands within ~10% of Google on all six.
 * Driving only: the cycling profile's speeds are a rider's, not traffic's.
 */
export function realisticDriveMin(distanceKm: number, orsSeconds: number): number {
  if (!(orsSeconds > 0)) return 0;
  const avgKmh = distanceKm / (orsSeconds / 3600);
  const slow = 45, fast = 80, cityFactor = 2.1, highwayFactor = 1.55;
  const t = Math.min(1, Math.max(0, (avgKmh - slow) / (fast - slow)));
  const factor = cityFactor + (highwayFactor - cityFactor) * t;
  return Math.max(1, Math.round((orsSeconds * factor) / 60));
}

export type Route = {
  distanceKm: number;
  durationMin: number;
  points: [number, number][]; // [lat, lng]
  steps: { text: string; distanceKm: number }[];
};

export function routesFromOrs(
  // deno-lint-ignore no-explicit-any
  geojson: any,
  maxPoints = 400,
  { driving = false }: { driving?: boolean } = {},
): Route[] {
  const features = Array.isArray(geojson?.features) ? geojson.features : [];
  // deno-lint-ignore no-explicit-any
  return features.map((f: any): Route => {
    const summary = f?.properties?.summary ?? {};
    const coords: [number, number][] = f?.geometry?.coordinates ?? [];
    const steps = (f?.properties?.segments ?? []).flatMap(
      // deno-lint-ignore no-explicit-any
      (s: any) => s?.steps ?? [],
    );
    return {
      distanceKm: Math.round((summary.distance ?? 0) / 100) / 10,
      durationMin: driving
        ? realisticDriveMin((summary.distance ?? 0) / 1000, summary.duration ?? 0)
        : Math.round((summary.duration ?? 0) / 60),
      points: thin(coords, maxPoints).map(([lng, lat]) => [
        round5(lat),
        round5(lng),
      ]),
      // deno-lint-ignore no-explicit-any
      steps: steps.map((s: any) => ({
        text: String(s?.instruction ?? ""),
        distanceKm: Math.round((s?.distance ?? 0) / 100) / 10,
      })),
    };
  });
}

// ── Geoapify autocomplete (format=json) → our place shape ──────────────────

export type PlaceHit = {
  id: string;
  name: string;
  subtitle: string;
  category: string;
  lat: number;
  lng: number;
};

// deno-lint-ignore no-explicit-any
export function placesFromGeoapify(reply: any): PlaceHit[] {
  // format=json gives { results: [...] }; accept GeoJSON features too, in
  // case the format parameter is ever dropped.
  // deno-lint-ignore no-explicit-any
  const rows: any[] = Array.isArray(reply?.results)
    ? reply.results
    : Array.isArray(reply?.features)
    // deno-lint-ignore no-explicit-any
    ? reply.features.map((f: any) => f?.properties ?? {})
    : [];
  const seen = new Set<string>();
  const out: PlaceHit[] = [];
  for (const p of rows) {
    const lat = p?.lat, lng = p?.lon;
    if (typeof lat !== "number" || typeof lng !== "number") continue;
    const name = String(
      p.name ?? p.address_line1 ?? p.street ?? p.city ?? p.formatted ?? "",
    ).trim();
    if (!name) continue;
    const subtitle = [p.city, p.county, p.state, p.country]
      .filter((x) => typeof x === "string" && x && x !== name)
      .filter((x, i, all) => all.indexOf(x) === i)
      .join(", ");
    const id = `geoapify:${p.place_id ?? `${round5(lat)},${round5(lng)}`}`;
    if (seen.has(id)) continue;
    seen.add(id);
    out.push({
      id,
      name,
      subtitle,
      category: String(p.result_type ?? "place"),
      lat: round5(lat),
      lng: round5(lng),
    });
  }
  return out;
}

/**
 * Puts places within [nearKm] of [near] first, keeping the provider's order
 * inside each group. The providers treat "near" as a hint only, so a search
 * for "Sarath City Capital Mall" from Hyderabad came back with Abu Dhabi's
 * Capital Mall second. Far places stay in the list (someone may mean them),
 * just after the ones around you.
 */
export function nearFirst<T extends LatLng>(
  places: T[],
  near: LatLng | undefined,
  nearKm = 150,
): T[] {
  if (!near) return places;
  const close = places.filter((p) => straightKm(near, p) <= nearKm);
  const far = places.filter((p) => straightKm(near, p) > nearKm);
  return [...close, ...far];
}

/** Lower-case letters and digits only: "Sri Sailam" and "Srisailam" match. */
export const compact = (s: string) =>
  s.toLowerCase().normalize("NFKD").replace(/[^\p{L}\p{N}]/gu, "");

/**
 * True when a search with spaces found nothing useful, so it's worth asking
 * again with the spaces taken out. The providers match whole words, and
 * Indian place names are written both ways ("Sri Sailam" / "Srisailam",
 * "Hi Tech" / "Hitech"): "sri sailam" found only a temple in Sri Lanka.
 * Useful = anything within [nearKm] of you, or without a position, any place
 * whose name holds the whole query.
 */
export function wantsJoinedRetry(
  q: string,
  places: { name: string; lat: number; lng: number }[],
  near: LatLng | undefined,
  nearKm = 150,
): boolean {
  if (!/\s/.test(q.trim())) return false;
  if (places.length === 0) return true;
  if (near) return !places.some((p) => straightKm(near, p) <= nearKm);
  const cq = compact(q);
  return !places.some((p) => compact(p.name).includes(cq));
}

/**
 * Adds the without-spaces answers to the first ones. Only places whose name
 * really holds the query count (so "newyork" can't pull in junk), and they
 * go first when they're nearer than anything the first search found.
 */
export function withJoined<T extends PlaceHit>(
  first: T[],
  joined: T[],
  q: string,
  near: LatLng | undefined,
  limit: number,
): T[] {
  const cq = compact(q);
  const good = joined.filter((p) => compact(p.name).includes(cq));
  if (good.length === 0) return first;
  const ids = new Set(good.map((p) => p.id));
  const rest = first.filter((p) => !ids.has(p.id));
  const nearest = (xs: T[]) =>
    near ? Math.min(...xs.map((p) => straightKm(near, p))) : Infinity;
  const goodFirst = !near || rest.length === 0 ||
    nearest(good) < nearest(rest);
  return (goodFirst ? [...good, ...rest] : [...rest, ...good]).slice(0, limit);
}

// ── OpenRouteService geocoding (Pelias) → our place shape ──────────────────

// The backup when Geoapify is down or out of quota.
// deno-lint-ignore no-explicit-any
export function placesFromPelias(geojson: any): PlaceHit[] {
  const features = Array.isArray(geojson?.features) ? geojson.features : [];
  const seen = new Set<string>();
  const out: PlaceHit[] = [];
  for (const f of features) {
    const p = f?.properties ?? {};
    const [lng, lat] = f?.geometry?.coordinates ?? [];
    if (typeof lat !== "number" || typeof lng !== "number") continue;
    const name = String(p.name ?? p.label ?? "").trim();
    if (!name) continue;
    const subtitle = [p.locality, p.county, p.region, p.country]
      .filter((x) => typeof x === "string" && x && x !== name)
      .filter((x, i, all) => all.indexOf(x) === i)
      .join(", ");
    const id = `ors:${p.gid ?? p.id ?? `${lat},${lng}`}`;
    if (seen.has(id)) continue;
    seen.add(id);
    out.push({
      id,
      name,
      subtitle,
      category: String(p.layer ?? "place"),
      lat: round5(lat),
      lng: round5(lng),
    });
  }
  return out;
}

// ── Nearest help by road ────────────────────────────────────────────────────

export type HelpPoint = {
  id: string;
  kind: string;
  name: string;
  subtitle: string;
  lat: number;
  lng: number;
  distance_m: number; // as the crow flies
};

export type RankedHelp = HelpPoint & {
  roadKm: number | null;
  driveMin: number | null;
};

/**
 * Orders help points by drive time, using an OpenRouteService matrix reply
 * (one source, one destination per point). A point the matrix can't reach
 * (null) goes after the reachable ones. Without a matrix, keeps the
 * straight-line order.
 */
export function rankByRoad(
  points: HelpPoint[],
  // deno-lint-ignore no-explicit-any
  matrix: any | null,
): RankedHelp[] {
  const durations: (number | null)[] = matrix?.durations?.[0] ?? [];
  const distances: (number | null)[] = matrix?.distances?.[0] ?? [];
  const ranked = points.map((p, i): RankedHelp => {
    const s = durations[i];
    const m = distances[i];
    return {
      ...p,
      // The matrix is driving-car: same correction as routes.
      driveMin: typeof s === "number"
        ? (typeof m === "number"
          ? realisticDriveMin(m / 1000, s)
          : Math.max(1, Math.round(s / 60)))
        : null,
      roadKm: typeof m === "number" ? Math.round(m / 100) / 10 : null,
    };
  });
  if (!matrix) return ranked;
  return ranked.sort((a, b) =>
    (a.driveMin ?? Infinity) - (b.driveMin ?? Infinity) ||
    a.distance_m - b.distance_m
  );
}

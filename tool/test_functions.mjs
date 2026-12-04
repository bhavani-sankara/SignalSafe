// Tests the Edge Functions' pure helpers with plain Node (22.6+):
//   node --experimental-strip-types tool/test_functions.mjs
import assert from "node:assert/strict";
import {
  isPoint,
  nearFirst,
  realisticDriveMin,
  wantsJoinedRetry,
  withJoined,
  placesFromGeoapify,
  placesFromPelias,
  routesFromOrs,
  straightKm,
  thin,
} from
  "../supabase/functions/_shared/shape.ts";

assert.equal(isPoint({ lat: 17.4, lng: 78.3 }), true);
assert.equal(isPoint({ lat: 97, lng: 0 }), false);
assert.equal(isPoint({ lat: "17", lng: 78 }), false);
assert.equal(isPoint(null), false);

const line = Array.from({ length: 1000 }, (_, i) => i);
const t = thin(line, 50);
assert.equal(t.length, 50);
assert.equal(t[0], 0);
assert.equal(t.at(-1), 999);
assert.deepEqual(thin([1, 2, 3], 50), [1, 2, 3]);

const [r] = routesFromOrs({
  features: [{
    geometry: { coordinates: [[78.348912, 17.440081], [78.86812, 16.07321]] },
    properties: {
      summary: { distance: 182345, duration: 13020 },
      segments: [{ steps: [{ instruction: "Head south", distance: 1200 }] }],
    },
  }],
});
assert.equal(r.distanceKm, 182.3);
assert.equal(r.durationMin, 217);
assert.deepEqual(r.points[0], [17.44008, 78.34891]); // flipped to [lat, lng]
assert.deepEqual(r.steps, [{ text: "Head south", distanceKm: 1.2 }]);
assert.deepEqual(routesFromOrs({}), []);

// Geoapify autocomplete, format=json.
const places = placesFromGeoapify({
  results: [
    {
      place_id: "51abc", name: "Srisailam", result_type: "city",
      county: "Nandyal", state: "Andhra Pradesh", country: "India",
      lat: 16.0733, lon: 78.8687,
    },
    { place_id: "51abc", name: "Srisailam", lat: 16.0733, lon: 78.8687 }, // twice → once
    { lat: 0, lon: 0 }, // no name → skipped
    { name: "No point" }, // no lat/lon → skipped
    {
      place_id: "51def", name: "London", city: "London",
      country: "United Kingdom", lat: 51.5072, lon: -0.1276,
    },
    // A street address has no name: falls back to the first address line.
    {
      address_line1: "12 MG Road", city: "Bengaluru", country: "India",
      lat: 12.97512345, lon: 77.60612345,
    },
  ],
});
assert.equal(places.length, 3);
assert.deepEqual(places[0], {
  id: "geoapify:51abc",
  name: "Srisailam",
  subtitle: "Nandyal, Andhra Pradesh, India",
  category: "city",
  lat: 16.0733,
  lng: 78.8687,
});
assert.equal(places[1].subtitle, "United Kingdom"); // city == name, not repeated
assert.equal(places[2].name, "12 MG Road");
assert.equal(places[2].id, "geoapify:12.97512,77.60612");
// GeoJSON replies work too.
assert.equal(
  placesFromGeoapify({
    features: [{ properties: { name: "X", lat: 1, lon: 2, place_id: "p" } }],
  })[0].id,
  "geoapify:p",
);
assert.deepEqual(placesFromGeoapify(null), []);

console.log("All function helper tests passed.");

// ── Nearest help by road ────────────────────────────────────────────────────
import { rankByRoad } from "../supabase/functions/_shared/shape.ts";

const pts = [
  { id: "a", kind: "hospital", name: "Across the river", subtitle: "", lat: 0, lng: 0, distance_m: 3000 },
  { id: "b", kind: "hospital", name: "Down the road", subtitle: "", lat: 0, lng: 0, distance_m: 6000 },
  { id: "c", kind: "hospital", name: "Unreachable", subtitle: "", lat: 0, lng: 0, distance_m: 1000 },
];
const byRoad = rankByRoad(pts, {
  durations: [[1500, 480, null]],
  distances: [[21000, 6400, null]],
});
assert.deepEqual(byRoad.map((p) => p.id), ["b", "a", "c"]);
assert.equal(byRoad[0].driveMin, 16); // 8 min on empty roads, made realistic
assert.equal(byRoad[0].roadKm, 6.4);
assert.equal(byRoad[2].driveMin, null);
// No matrix: straight-line order kept, no drive times.
const plain = rankByRoad(pts, null);
assert.deepEqual(plain.map((p) => p.id), ["a", "b", "c"]);
assert.equal(plain[0].driveMin, null);
console.log("Nearest-help tests passed.");

// OpenRouteService geocoding, the backup when Geoapify is down.
const ors = placesFromPelias({
  features: [
    {
      geometry: { coordinates: [76.6552, 12.3052] },
      properties: {
        gid: "openstreetmap:venue:way/123", layer: "venue",
        name: "Mysore Palace", locality: "Mysuru", county: "Mysuru",
        region: "Karnataka", country: "India",
      },
    },
    // Same place twice: kept once.
    {
      geometry: { coordinates: [76.6552, 12.3052] },
      properties: { gid: "openstreetmap:venue:way/123", name: "Mysore Palace" },
    },
    { geometry: { coordinates: [1, 2] }, properties: {} }, // no name: dropped
    { geometry: {}, properties: { name: "Nowhere" } }, // no point: dropped
  ],
});
assert.equal(ors.length, 1);
assert.deepEqual(ors[0], {
  id: "ors:openstreetmap:venue:way/123",
  name: "Mysore Palace",
  subtitle: "Mysuru, Karnataka, India",
  category: "venue",
  lat: 12.3052,
  lng: 76.6552,
});
assert.deepEqual(placesFromPelias(null), []);
console.log("pelias ok");

// Straight-line distance, as openrouteservice checks it for alternatives.
const gachibowli = { lat: 17.4401, lng: 78.3489 };
const srisailam = { lat: 16.0733, lng: 78.8681 };
// One degree of latitude is 6371 * pi / 180 = 111.19 km.
assert.equal(straightKm({ lat: 0, lng: 0 }, { lat: 1, lng: 0 }).toFixed(2), "111.19");
// 152 km south and 55 km east: about 162 km, over the 100 km limit.
assert.equal(Math.round(straightKm(gachibowli, srisailam)), 162);
assert.equal(straightKm(gachibowli, gachibowli), 0);
assert.ok(straightKm({ lat: 0, lng: 179.9 }, { lat: 0, lng: -179.9 }) < 25);
console.log("straightKm ok");

// Places around you come first; far ones stay, after them, in provider order.
{
  const hyd = { lat: 17.44, lng: 78.35 };
  const got = nearFirst([
    { name: "Sarat City Capital Mall", lat: 17.46, lng: 78.36 },
    { name: "Capital Mall", lat: 24.45, lng: 54.38 }, // Abu Dhabi
    { name: "LuLu Capital Mall", lat: 24.45, lng: 54.38 },
    { name: "Capital Mall Kukatpally", lat: 17.49, lng: 78.41 },
  ], hyd).map((p) => p.name);
  assert.deepEqual(got, [
    "Sarat City Capital Mall",
    "Capital Mall Kukatpally",
    "Capital Mall",
    "LuLu Capital Mall",
  ]);
  assert.deepEqual(nearFirst([{ lat: 1, lng: 1 }], undefined), [{ lat: 1, lng: 1 }]);
}

// "sri sailam" → retry as "srisailam" (Rehaan's real search, 2026-12-04).
{
  const hyd = { lat: 17.44, lng: 78.35 };
  const lanka = { id: "g:lk", name: "Poonewa Sri Sailamaya Viharasthanay", lat: 8.5, lng: 80.4 };
  const town = { id: "g:ss", name: "Srisailam", lat: 16.07, lng: 78.87 };
  const project = { id: "g:sp", name: "Srisailam Project", lat: 16.09, lng: 78.9 };
  assert.equal(wantsJoinedRetry("sri sailam", [lanka], hyd), true);
  assert.equal(wantsJoinedRetry("sri sailam", [], undefined), true);
  assert.equal(wantsJoinedRetry("srisailam", [], hyd), false); // no space
  assert.equal(
    wantsJoinedRetry("inorbit mall", [{ name: "Inorbit Mall", lat: 17.43, lng: 78.38 }], hyd),
    false,
  );
  assert.deepEqual(
    withJoined([lanka], [town, project], "sri sailam", hyd, 8).map((p) => p.id),
    ["g:ss", "g:sp", "g:lk"],
  );
  // Joined answers that don't hold the query are ignored.
  assert.deepEqual(
    withJoined([lanka], [{ id: "g:x", name: "Somewhere Else", lat: 17.4, lng: 78.3 }], "sri sailam", hyd, 8)
      .map((p) => p.id),
    ["g:lk"],
  );
  console.log("joined retry ok");
}

// Realistic drive times land within ~12% of Google Maps on the six trips
// they were calibrated on (Rehaan, 2026-12-04, from Gachibowli).
{
  const trips = [
    // [name, ORS km, ORS min, Google min]
    ["Inorbit Mall", 5.9, 9, 21],
    ["Charminar", 20.7, 29, 61],
    ["Secunderabad station", 21, 30, 59],
    ["Airport", 32.4, 26, 43],
    ["Warangal", 213.4, 147, 212],
    ["Srisailam", 223.7, 162, 282],
  ];
  for (const [name, km, orsMin, google] of trips) {
    const ours = realisticDriveMin(km, orsMin * 60);
    const off = Math.abs(ours - google) / google;
    assert.ok(off <= 0.12, `${name}: ${ours} min vs Google ${google} (${Math.round(off * 100)}% off)`);
  }
  assert.equal(realisticDriveMin(0, 0), 0);
  // Routes from ORS: realistic only when asked (driving), as-is for bikes.
  const fc = { features: [{ properties: { summary: { distance: 20700, duration: 1740 }, segments: [] }, geometry: { coordinates: [] } }] };
  assert.equal(routesFromOrs(fc)[0].durationMin, 29);
  assert.equal(routesFromOrs(fc, 400, { driving: true })[0].durationMin, 61);
  console.log("realistic drive times ok");
}

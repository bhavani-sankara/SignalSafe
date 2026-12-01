// Tests the Edge Functions' pure helpers with plain Node (22.6+):
//   node --experimental-strip-types tool/test_functions.mjs
import assert from "node:assert/strict";
import {
  isPoint,
  placesFromPelias,
  placesFromPhoton,
  routesFromOrs,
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

const places = placesFromPhoton({
  features: [
    {
      geometry: { coordinates: [78.8687, 16.0733] },
      properties: {
        osm_type: "N", osm_id: 1, name: "Srisailam", osm_value: "town",
        county: "Nandyal", state: "Andhra Pradesh", country: "India",
      },
    },
    { // same place twice → once
      geometry: { coordinates: [78.8687, 16.0733] },
      properties: { osm_type: "N", osm_id: 1, name: "Srisailam" },
    },
    { geometry: { coordinates: [0, 0] }, properties: {} }, // no name → skipped
    {
      geometry: { coordinates: [-0.1276, 51.5072] },
      properties: { osm_type: "R", osm_id: 2, name: "London", country: "United Kingdom", city: "London" },
    },
  ],
});
assert.equal(places.length, 2);
assert.equal(places[0].subtitle, "Nandyal, Andhra Pradesh, India");
assert.equal(places[0].category, "town");
assert.equal(places[1].subtitle, "United Kingdom"); // city == name, not repeated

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
assert.equal(byRoad[0].driveMin, 8);
assert.equal(byRoad[0].roadKm, 6.4);
assert.equal(byRoad[2].driveMin, null);
// No matrix: straight-line order kept, no drive times.
const plain = rankByRoad(pts, null);
assert.deepEqual(plain.map((p) => p.id), ["a", "b", "c"]);
assert.equal(plain[0].driveMin, null);
console.log("Nearest-help tests passed.");

// OpenRouteService geocoding, the backup when Photon is down.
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

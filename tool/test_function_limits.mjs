// Runs the real route / search / nearest-help handlers against a fake
// database and fake providers, to check how they behave at each limit.
//   node --experimental-strip-types tool/test_function_limits.mjs
import assert from "node:assert/strict";

const env = { SUPABASE_URL: "https://db", SUPABASE_SERVICE_ROLE_KEY: "svc", ORS_API_KEY: "ors", GEOAPIFY_API_KEY: "geo" };
let handler;
globalThis.Deno = { env: { get: (k) => env[k] }, serve: (h) => { handler = h; } };

let over = null; // what take_api_calls answers
let calls = [];
globalThis.fetch = async (url, init = {}) => {
  const u = String(url);
  if (u.includes("take_api_calls")) {
    calls.push(JSON.parse(init.body).checks.map((c) => c.bucket));
    return Response.json(Array.isArray(over) ? over.shift() : over);
  }
  calls.push(u.split("?")[0]);
  if (u.includes("geocode/autocomplete")) return new Response(JSON.stringify({ results: [] }));
  if (u.includes("pelias")) return new Response(JSON.stringify({ features: [] }));
  if (u.includes("nearest_pois")) {
    return new Response(JSON.stringify([{ id: "a", kind: "hospital", name: "H", lat: 1, lng: 1, distance_m: 10 }]));
  }
  if (u.includes("matrix")) return new Response(JSON.stringify({ durations: [[60]], distances: [[1000]] }));
  if (u.includes("directions")) return Response.json({features: [{
    properties: {summary: {distance: 16000, duration: 1500}},
    geometry: {coordinates: [[78,17],[78.1,17.1]]},
  }]});
  if (u.includes("/v1/routing")) return Response.json({features: [{
    properties: {distance: 16000, time: 1500, legs: [{steps: [
      {distance: 16000, instruction: {text:"Continue"}},
    ]}]},
    geometry: {type:"MultiLineString", coordinates: [[[78,17],[78.1,17.1]]]},
  }]});
  return new Response("?", { status: 404 });
};
const quiet = console.error;
console.error = () => {};

const load = async (fn) => {
  await import(`../supabase/functions/${fn}/index.ts`);
  return handler;
};
let ip = 0;
const call = async (h, body, answer) => {
  over = answer;
  calls = [];
  const res = await h(new Request("http://f", {
    method: "POST",
    body: JSON.stringify(body),
    headers: { "x-forwarded-for": `spoofed, 10.0.0.${++ip}` },
  }));
  return { status: res.status, body: await res.json(), calls };
};
const providerCalls = (c) => c.filter((x) => typeof x === "string" && !x.startsWith("https://db"));

// Per-address limits refuse immediately. An exhausted ORS budget can
// still use Geoapify, subject to the same shared budget as search.
const route = await load("route");
const trip = { from: { lat: 17, lng: 78 }, to: { lat: 17.1, lng: 78.1 } };
let r = await call(route, trip, null);
assert.equal(r.status, 200);
assert.deepEqual(r.calls[0].map((b) => b.replace(/10\.0\.0\.\d+/, "IP")), [
  "route:ip:IP:m", "route:ip:IP:d", "budget:ors-directions",
]);
assert.ok(r.calls[0][0].includes(`10.0.0.${ip}`), "counted against the real address, not the spoofed one");
r = await call(route, trip, 0);
assert.equal(r.status, 429);
assert.match(r.body.error, /Wait a minute/);
assert.equal(providerCalls(r.calls).length, 0, "ORS not called");
r = await call(route, trip, [2, null]);
assert.equal(r.status, 200);
assert.equal(r.body.provider, "Geoapify");
assert.deepEqual(r.calls[1], ["budget:geoapify"]);
assert.equal(providerCalls(r.calls).length, 1);
for (const mode of ["car","motorcycle","scooter","transit"]) {
  r = await call(route, {...trip, mode}, [mode === "car" ? 2 : null, 0]);
  assert.equal(r.status, 503);
  assert.match(r.body.error, /busy/);
  assert.equal(providerCalls(r.calls).length, 0);
}

// Search: Geoapify's budget gone → falls back to ORS's geocoder.
const search = await load("search");
r = await call(search, { q: "temple" }, null);
assert.equal(r.body.source, "Geoapify");
r = await call(search, { q: "temple" }, 2);
assert.equal(r.body.source, "openrouteservice");
assert.deepEqual(r.calls[1], ["budget:ors-geocode"]);
assert.ok(!providerCalls(r.calls).some((u) => u.includes("geoapify")));
r = await call(search, { q: "temple" }, 0);
assert.equal(r.status, 429, "per-address limit refuses outright");

// Nearest help answers SOS: limits never refuse it, they only skip the
// drive-time lookup.
const help = await load("nearest-help");
r = await call(help, { lat: 17, lng: 78 }, null);
assert.equal(r.body.byRoad, true);
for (const answer of [0, 2]) {
  r = await call(help, { lat: 17, lng: 78 }, answer);
  assert.equal(r.status, 200);
  assert.equal(r.body.byRoad, false);
  assert.equal(r.body.help.length, 1);
  assert.ok(!providerCalls(r.calls).some((u) => u.includes("matrix")));
}

console.error = quiet;
console.log("Function limit tests passed.");

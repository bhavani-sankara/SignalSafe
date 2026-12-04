// Times our search and route functions on the hosted project, step by step,
// so speed work starts from numbers instead of guesses.
//
//   node tool/measure_speed.mjs            (5 runs of each; Node 18 or newer)
//   node tool/measure_speed.mjs 3          (3 runs)
//
// Run it from where the app's users are (India), on the network you'd use.
// It makes about 30 searches and 20 routes, well inside the free daily
// budgets, and spaces the routes out to stay under the per-minute limit.
//
// What it prints, per call (medians at the end):
//   total     what the app waits for, end to end
//   floor     an OPTIONS call to the same function, which does no work:
//             the network trip to Supabase and back, nothing else
//   limits    our rate-limit check in the database (from Server-Timing)
//   provider  Geoapify / openrouteservice answering our function
//   shape     our function turning the provider's answer into ours
//   other     total − everything above: Supabase's gateway, starting the
//             function, sending the body
// Server-Timing only shows once the functions with timing are deployed;
// before that, limits/provider/shape read "-".

const URL = process.env.SUPABASE_URL ??
  "https://qklgdscmtmfbgcfstyha.supabase.co";
const KEY = process.env.SUPABASE_ANON_KEY ??
  "sb_publishable_SIrZ3U6hkaePHOn155YTuA_VlwmEoml";
const RUNS = Number(process.argv[2]) || 5;

const headers = {
  apikey: KEY,
  Authorization: `Bearer ${KEY}`,
  "Content-Type": "application/json",
};

const HERE = { lat: 17.4401, lng: 78.3489 }; // Gachibowli
const SHORT = { lat: 17.3616, lng: 78.4747 }; // Charminar, ~20 km
const LONG = { lat: 16.0733, lng: 78.8684 }; // Srisailam, ~180 km

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function timing(res) {
  const out = {};
  for (const part of (res.headers.get("server-timing") ?? "").split(",")) {
    const m = part.trim().match(/^([\w-]+);dur=([\d.]+)/);
    if (m) out[m[1]] = (out[m[1]] ?? 0) + Number(m[2]);
  }
  return out;
}

async function call(fn, body) {
  const start = performance.now();
  const res = await fetch(`${URL}/functions/v1/${fn}`, {
    method: body ? "POST" : "OPTIONS",
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  const total = performance.now() - start;
  const t = timing(res);
  const limits = t.limits;
  const shape = t.shape;
  const provider = Object.entries(t)
    .filter(([k]) => k !== "limits" && k !== "shape")
    .reduce((a, [, v]) => a + v, 0) || undefined;
  return {
    status: res.status,
    total,
    limits,
    provider,
    shape,
    bytes: text.length,
    region: res.headers.get("x-sb-edge-region") ?? "?",
  };
}

const median = (xs) => {
  const v = xs.filter((x) => x !== undefined).sort((a, b) => a - b);
  return v.length ? v[Math.floor(v.length / 2)] : undefined;
};
const ms = (x) => (x === undefined ? "    -" : `${Math.round(x)}`.padStart(5));

async function measure(label, fn, makeBody, pause = 0) {
  const floor = [];
  const rows = [];
  for (let i = 0; i < RUNS; i++) {
    floor.push((await call(fn)).total);
    rows.push(await call(fn, makeBody(i)));
    if (pause) await sleep(pause);
  }
  console.log(`\n${label}`);
  console.log("  status  total  floor limits provider shape  other  bytes  region");
  rows.forEach((r, i) => {
    const known = (r.limits ?? 0) + (r.provider ?? 0) + (r.shape ?? 0);
    console.log(
      `  ${r.status}    ${ms(r.total)}  ${ms(floor[i])}  ${ms(r.limits)}  ${ms(r.provider)}  ${ms(r.shape)}  ${ms(r.total - floor[i] - known)}  ${String(r.bytes).padStart(6)}  ${r.region}`,
    );
  });
  const med = (k) => median(rows.map((r) => r[k]));
  console.log(
    `  median  ${ms(med("total"))}  ${ms(median(floor))}  ${ms(med("limits"))}  ${ms(med("provider"))}  ${ms(med("shape"))}`,
  );
}

console.log(`Timing ${URL} (${RUNS} runs each, all times in ms)`);
// Warm up the connection and the functions, so cold starts don't skew it.
await call("search", { q: "warm up", ...HERE });
await call("route", { from: HERE, to: SHORT, mode: "car", alternatives: false });

// A different text each run, so nothing anywhere can answer from a cache.
const places = ["charminar", "golconda", "hitech city", "secunderabad", "begumpet", "kukatpally", "uppal", "lb nagar"];
await measure(
  "Search (what each typed search costs)",
  "search",
  (i) => ({ q: places[i % places.length], ...HERE, limit: 8 }),
);
await measure(
  "Route, short (~20 km, with alternatives)",
  "route",
  () => ({ from: HERE, to: SHORT, mode: "car", alternatives: true }),
  4000,
);
await measure(
  "Route, long (~180 km)",
  "route",
  () => ({ from: HERE, to: LONG, mode: "car", alternatives: true }),
  4000,
);

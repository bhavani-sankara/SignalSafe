// Tests the shared rate-limit helpers with plain Node (22.6+):
//   node --experimental-strip-types tool/test_limits.mjs
import assert from "node:assert/strict";
import { clientIp, tooMany } from "../supabase/functions/_shared/http.ts";
import { budget, budgets, callerChecks, limitMessage, take } from "../supabase/functions/_shared/limits.ts";

const h = (o) => new Headers(o);

// ── Who's calling ───────────────────────────────────────────────────────────
// A client can put anything at the front of x-forwarded-for; the proxy
// appends the real address. Never trust the first entry.
assert.equal(clientIp(h({ "x-forwarded-for": "spoofed, 68.65.164.215" })), "68.65.164.215");
assert.equal(clientIp(h({ "x-forwarded-for": "1.1.1.1,2.2.2.2, 68.65.164.215 " })), "68.65.164.215");
assert.equal(clientIp(h({ "x-forwarded-for": "spoofed, 68.65.164.215", "cf-connecting-ip": "68.65.164.215" })), "68.65.164.215");
assert.equal(clientIp(h({ "cf-connecting-ip": " 2001:db8::1 " })), "2001:db8::1");
assert.equal(clientIp(h({})), "unknown");
assert.equal(clientIp(h({ "cf-connecting-ip": "x".repeat(500) })).length, 64, "bounded");

// Changing the spoofed part doesn't escape the per-instance limit.
const req = (fake) => new Request("http://x", { headers: { "x-forwarded-for": `${fake}, 9.9.9.9` } });
let blocked = false;
for (let i = 0; i < 6; i++) blocked = tooMany(req(`fake-${i}`), 5);
assert.equal(blocked, true);

// ── The checks for a call ───────────────────────────────────────────────────
const checks = callerChecks("route", h({ "cf-connecting-ip": "9.9.9.9" }), 20, 300);
assert.deepEqual(checks, [
  { bucket: "route:ip:9.9.9.9:m", seconds: 60, limit: 20 },
  { bucket: "route:ip:9.9.9.9:d", seconds: 86400, limit: 300 },
]);
assert.deepEqual(budget("ors-directions", budgets.orsDirections), { bucket: "budget:ors-directions", seconds: 86400, limit: 1800 });
// Under every free plan's cap.
assert.ok(budgets.orsDirections < 2000 && budgets.orsMatrix < 500 && budgets.orsGeocode < 1000 && budgets.geoapify < 3000);

// ── Talking to the database ─────────────────────────────────────────────────
const db = (answer, status = 200) => {
  const calls = [];
  return {
    calls,
    url: "https://db",
    key: "service",
    fetch: async (url, init) => {
      calls.push({ url, body: JSON.parse(init.body), auth: init.headers.Authorization });
      if (answer instanceof Error) throw answer;
      return new Response(JSON.stringify(answer), { status });
    },
  };
};
const all = [...checks, budget("ors-directions", 1800)];
{
  const d = db(null);
  assert.equal(await take(d, all), null, "all within limits");
  assert.equal(d.calls.length, 1, "one round trip");
  assert.equal(d.calls[0].url, "https://db/rest/v1/rpc/take_api_calls");
  assert.deepEqual(d.calls[0].body, { checks: all });
  assert.equal(d.calls[0].auth, "Bearer service");
}
assert.equal(await take(db(2), all), all[2], "names the limit that was hit");
assert.equal(limitMessage(all[2]), "This service is busy for today. Try again later.");
assert.equal(limitMessage(all[0]), "Too many requests. Wait a minute and try again.");
// The counter being down never blocks people.
const quiet = console.error;
console.error = () => {};
assert.equal(await take(db(new Error("down")), all), null);
assert.equal(await take(db({ message: "boom" }, 500), all), null);
console.error = quiet;
assert.equal(await take(null, all), null, "no database configured");

console.log("Rate limit tests passed.");

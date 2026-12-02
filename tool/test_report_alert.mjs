// Tests push-report-alert's logic with plain Node (22.6+):
//   node --experimental-strip-types tool/test_report_alert.mjs
import assert from "node:assert/strict";
import {
  freshForMinutes,
  handleReportInsert,
  isTrustedCaller,
  sameSecret,
} from "../supabase/functions/_shared/report_alert.ts";

const id = "11111111-2222-4333-8444-555555555555";
const now = new Date("2026-12-03T10:00:00Z");
const row = { id, level: "none", operator: "jio", tech: "4G", lat: 16.75, lng: 78.61 };

// ── Who may call it ─────────────────────────────────────────────────────────
const h = (o) => new Headers(o);
const env = { serviceKey: "service-key", webhookSecret: "hook-secret" };
assert.equal(isTrustedCaller(h({ authorization: "Bearer service-key" }), env), true);
assert.equal(isTrustedCaller(h({ "x-webhook-secret": "hook-secret" }), env), true);
assert.equal(isTrustedCaller(h({ authorization: "Bearer sb_publishable_x" }), env), false, "the app's public key isn't enough");
assert.equal(isTrustedCaller(h({ authorization: "Bearer service-ke" }), env), false);
assert.equal(isTrustedCaller(h({}), env), false);
assert.equal(isTrustedCaller(h({ "x-webhook-secret": "" }), { serviceKey: "k" }), false, "no secret set = header ignored");
assert.equal(isTrustedCaller(h({ authorization: "Bearer " }), { serviceKey: "" }), false, "empty key never matches");
assert.equal(sameSecret("abc", "abc"), true);
assert.equal(sameSecret("abc", "abd"), false);
assert.equal(sameSecret("abc", "abcd"), false);

// ── A fake database + FCM ───────────────────────────────────────────────────
function fakeDb({ claimRows = [row], people = [{ token: "t1", trip_name: "Weekend" }, { token: "t2", trip_name: "Temple" }] } = {}) {
  const calls = [];
  const fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method, body: init.body, headers: init.headers });
    const u = String(url);
    const ok = (data) => new Response(JSON.stringify(data), { status: 200 });
    if (u.includes("/rest/v1/reports?")) return ok(claimRows);
    if (u.includes("/rpc/who_to_alert_for_report")) return ok(people);
    if (u.includes("/rest/v1/device_tokens")) return new Response(null, { status: 204 });
    return new Response("nope", { status: 404 });
  };
  const pushes = [];
  const send = async (_sa, token, push) => {
    pushes.push({ token, push });
    return token === "t2" ? "gone" : "sent";
  };
  return { calls, pushes, deps: { url: "https://db", serviceKey: "service-key", sa: {}, fetch, send, now: () => now } };
}

// A forged body can't change what the push says: it comes from the row.
{
  const db = fakeDb();
  const forged = {
    type: "INSERT",
    record: { id, level: "none", operator: "CLICK evil.example TO", tech: "WIN", lat: 0, lng: 0 },
  };
  const out = await handleReportInsert(forged, db.deps);
  assert.deepEqual(out, { status: 200, body: { sent: 1, removed: 1 } });
  assert.equal(db.pushes.length, 2);
  for (const p of db.pushes) {
    assert.match(p.push.body, /^JIO 4G, on the way for/);
    assert.doesNotMatch(p.push.body, /evil/);
    assert.equal(p.push.data.lat, "16.75");
  }
  // The claim is one atomic update with every condition in it.
  const claim = db.calls[0];
  assert.equal(claim.method, "PATCH");
  assert.match(claim.url, new RegExp(`id=eq\\.${id}`));
  assert.match(claim.url, /alerted_at=is\.null/);
  assert.match(claim.url, /hidden=is\.false/);
  assert.match(claim.url, /level=in\.\(weak,none\)/);
  const since = new Date(now.getTime() - freshForMinutes * 60_000).toISOString();
  assert.ok(claim.url.includes(`created_at=gte.${encodeURIComponent(since)}`));
  assert.deepEqual(JSON.parse(claim.body), { alerted_at: now.toISOString() });
  assert.equal(claim.headers.Prefer, "return=representation");
  // The dead token gets cleaned up.
  assert.match(decodeURIComponent(db.calls.at(-1).url), /device_tokens\?token=in\.\("t2"\)/);
}

// Already alerted, too old, hidden or "good": the claim matches nothing,
// so nobody is pushed.
{
  const db = fakeDb({ claimRows: [] });
  const out = await handleReportInsert({ type: "INSERT", record: { id } }, db.deps);
  assert.equal(out.status, 200);
  assert.match(out.body.skipped, /already alerted/);
  assert.equal(db.pushes.length, 0);
  assert.equal(db.calls.length, 1, "no lookup of who to alert");
}

// Junk ids never reach the database (no query injection through the URL).
for (const bad of [null, {}, { type: "UPDATE", record: { id } }, { type: "INSERT", record: { id: `${id}&hidden=is.true` } }, { type: "INSERT", record: { id: 42 } }]) {
  const db = fakeDb();
  const out = await handleReportInsert(bad, db.deps);
  assert.deepEqual(out, { status: 200, body: { skipped: "not a new report" } });
  assert.equal(db.calls.length, 0);
}

// A database error is reported, not swallowed.
{
  const db = fakeDb();
  db.deps.fetch = async () => new Response("boom", { status: 500 });
  const errors = console.error;
  console.error = () => {};
  const out = await handleReportInsert({ type: "INSERT", record: { id } }, db.deps);
  console.error = errors;
  assert.equal(out.status, 502);
}

console.log("Report alert tests passed.");

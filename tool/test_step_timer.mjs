// Server-Timing from stepTimer (supabase/functions/_shared/http.ts).
import assert from "node:assert/strict";
import { stepTimer } from "../supabase/functions/_shared/http.ts";

const t = stepTimer();
assert.deepEqual(t.header(), {}, "no steps, no header");
const v = await t.time("limits", new Promise((r) => setTimeout(() => r(7), 20)));
assert.equal(v, 7);
await assert.rejects(t.time("provider", async () => { throw new Error("down"); }));
const h = t.header()["Server-Timing"];
assert.match(h, /^limits;dur=\d+, provider;dur=\d+$/, h);
assert.ok(Number(h.match(/limits;dur=(\d+)/)[1]) >= 15, "measures the wait");
console.log("Step timer tests passed.");

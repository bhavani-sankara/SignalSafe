// Tests the push helpers with plain Node (22.6+):
//   node --experimental-strip-types tool/test_push.mjs
import assert from "node:assert/strict";
import { makeJwt, pemToDer, reportAlert } from "../supabase/functions/_shared/fcm.ts";

// A throwaway key, made here, standing in for a real service account.
const pair = await crypto.subtle.generateKey(
  { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
  true,
  ["sign", "verify"],
);
const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
const pem = "-----BEGIN PRIVATE KEY-----\n" +
  Buffer.from(der).toString("base64").match(/.{1,64}/g).join("\n") +
  "\n-----END PRIVATE KEY-----\n";
assert.deepEqual(pemToDer(pem), der);

const sa = { project_id: "signalsafe-test", client_email: "push@signalsafe-test.iam.gserviceaccount.com", private_key: pem };
const jwt = await makeJwt(sa, 1_700_000_000);
const [h, c, s] = jwt.split(".");
const decode = (x) => JSON.parse(Buffer.from(x, "base64url").toString());
assert.deepEqual(decode(h), { alg: "RS256", typ: "JWT" });
assert.equal(decode(c).iss, sa.client_email);
assert.equal(decode(c).exp - decode(c).iat, 3600);
assert.equal(decode(c).scope, "https://www.googleapis.com/auth/firebase.messaging");
const ok = await crypto.subtle.verify(
  "RSASSA-PKCS1-v1_5",
  pair.publicKey,
  Buffer.from(s, "base64url"),
  new TextEncoder().encode(`${h}.${c}`),
);
assert.equal(ok, true, "signature verifies with the matching public key");

const push = reportAlert(
  { id: "r1", level: "none", operator: "jio", tech: "4G", lat: 16.75, lng: 78.61 },
  "Weekend Trip",
);
assert.equal(push.title, "No signal reported on your route");
assert.match(push.body, /JIO 4G, on the way for "Weekend Trip"/);
assert.deepEqual(push.data, { kind: "report", reportId: "r1", lat: "16.75", lng: "78.61" });
console.log("Push helper tests passed.");

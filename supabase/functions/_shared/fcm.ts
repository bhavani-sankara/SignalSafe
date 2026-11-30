// Sending pushes with Firebase Cloud Messaging (the HTTP v1 API).
//
// FCM wants a short-lived Google access token. We make one from the Firebase
// service account (a JSON file you download once from the Firebase console
// and store as the FCM_SERVICE_ACCOUNT secret): sign a small JWT with its
// private key, trade it for a token, reuse it for up to an hour.
//
// Only standard Web Crypto is used, so this runs in Supabase's Deno and in
// plain Node for tests (tool/test_push.mjs).

export type ServiceAccount = {
  project_id: string;
  client_email: string;
  private_key: string; // PEM, "-----BEGIN PRIVATE KEY-----…"
};

const b64url = (bytes: Uint8Array) =>
  btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

const text = (s: string) => new TextEncoder().encode(s);

/** PEM private key → the raw bytes Web Crypto wants. */
export function pemToDer(pem: string): Uint8Array {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}

/** The signed JWT Google trades for an access token. */
export async function makeJwt(sa: ServiceAccount, nowSec: number) {
  const header = b64url(text(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claims = b64url(text(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: nowSec,
    exp: nowSec + 3600,
  })));
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = new Uint8Array(
    await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, text(`${header}.${claims}`)),
  );
  return `${header}.${claims}.${b64url(sig)}`;
}

let cached: { token: string; until: number } | null = null;

export async function accessToken(sa: ServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cached && cached.until > now + 60) return cached.token;
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: await makeJwt(sa, now),
    }),
  });
  if (!res.ok) throw new Error(`Google token: ${res.status} ${await res.text()}`);
  const data = await res.json();
  cached = { token: data.access_token, until: now + (data.expires_in ?? 3600) };
  return cached.token;
}

export type Push = {
  title: string;
  body: string;
  data?: Record<string, string>;
};

/** What a heads-up about a new dead-zone report says. */
export function reportAlert(
  report: { id: string; level: string; operator: string; tech: string; lat: number; lng: number },
  tripName: string,
): Push {
  const what = report.level === "none" ? "No signal" : "Weak signal";
  return {
    title: `${what} reported on your route`,
    body: `${report.operator.toUpperCase()} ${report.tech}, on the way for "${tripName}". ` +
      "Download your trip for offline before you go.",
    data: {
      kind: "report",
      reportId: report.id,
      lat: String(report.lat),
      lng: String(report.lng),
    },
  };
}

/**
 * Sends one push. Returns "sent", "gone" (the app was uninstalled or the
 * token expired: delete it) or "failed".
 */
export async function send(
  sa: ServiceAccount,
  token: string,
  push: Push,
): Promise<"sent" | "gone" | "failed"> {
  const res = await fetch(
    `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${await accessToken(sa)}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        message: {
          token,
          notification: { title: push.title, body: push.body },
          data: push.data ?? {},
          android: { priority: "high" },
        },
      }),
    },
  );
  if (res.ok) return "sent";
  const err = await res.text();
  if (res.status === 404 || err.includes("UNREGISTERED")) return "gone";
  console.error("FCM", res.status, err);
  return "failed";
}

// Prints our route distance and drive time for a few everyday trips, so
// they can be compared with what Google Maps says for the same trips.
//
//   node tool/route_check.mjs        (Node 18 or newer; 6 routes)
//
// From Gachibowli, Hyderabad. Spaced out to stay under the route limit.

const URL = process.env.SUPABASE_URL ??
  "https://kpuzcbwuhvngebbixgbc.supabase.co";
const KEY = process.env.SUPABASE_ANON_KEY ??
  "sb_publishable_1lxN1b3p6HE0MnnSdJuwcQ_t58j8IT0";

const FROM = { lat: 17.4401, lng: 78.3489, name: "Gachibowli (DLF Cyber City)" };
const TRIPS = [
  ["Inorbit Mall", 17.4344, 78.3866],
  ["Charminar", 17.3616, 78.4747],
  ["Secunderabad Railway Station", 17.4337, 78.5016],
  ["Rajiv Gandhi International Airport", 17.2403, 78.4294],
  ["Warangal Fort", 17.9580, 79.6119],
  ["Srisailam", 16.0733, 78.8684],
];

const fmt = (m) => (m >= 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`);

console.log(`From ${FROM.name}, by car:\n`);
for (const [name, lat, lng] of TRIPS) {
  const res = await fetch(`${URL}/functions/v1/route`, {
    method: "POST",
    headers: {
      apikey: KEY,
      Authorization: `Bearer ${KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ from: FROM, to: { lat, lng }, mode: "car", alternatives: false }),
  });
  const body = await res.json().catch(() => ({}));
  const r = body.routes?.[0];
  console.log(r
    ? `${name.padEnd(36)} ${String(r.distanceKm).padStart(6)} km   ${fmt(r.durationMin)}`
    : `${name.padEnd(36)} ${res.status} ${body.error ?? ""}`);
  await new Promise((ok) => setTimeout(ok, 3500));
}
console.log("\nNow check the same trips in Google Maps (leave now, by car) and");
console.log("paste both here.");

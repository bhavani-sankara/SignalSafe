// Checks how well place search finds everyday places, through our real
// search function, so "search can't find X" is answered with evidence.
//
//   node tool/search_check.mjs                 (Node 18 or newer)
//   node tool/search_check.mjs "Apollo" "IKEA"  (your own searches)
//
// Searches near Gachibowli, Hyderabad by default. Set NEAR="lat,lng" to
// search near somewhere else. About 20 searches: well inside the free daily
// budget (Geoapify allows 3,000 a day).
//
// For each search it prints what came back: the name, the kind of result
// (amenity = a named place like a shop or hospital; street, city… =
// addresses), how far it is, and who answered (Geoapify or the backup).
// A search that only finds streets or far-away towns means the place isn't
// in the map data our free search uses (OpenStreetMap), not a bug in the app.

const URL = process.env.SUPABASE_URL ??
  "https://kpuzcbwuhvngebbixgbc.supabase.co";
const KEY = process.env.SUPABASE_ANON_KEY ??
  "sb_publishable_1lxN1b3p6HE0MnnSdJuwcQ_t58j8IT0";
const [lat, lng] = (process.env.NEAR ?? "17.4401,78.3489").split(",")
  .map(Number);

// Everyday searches people make, from big landmarks to chain shops.
const DEFAULT = [
  "Charminar",
  "Rajiv Gandhi International Airport",
  "Secunderabad Railway Station",
  "Inorbit Mall",
  "Sarath City Capital Mall",
  "IKEA Hyderabad",
  "AIG Hospitals",
  "Apollo Hospital Jubilee Hills",
  "KIMS Hospital",
  "Paradise Biryani",
  "Starbucks",
  "DMart",
  "Ratnadeep",
  "Gachibowli Stadium",
  "Hitech City Metro Station",
  "Durgam Cheruvu",
  "IIIT Hyderabad",
  "Osmania University",
  "Wipro Circle",
  "Prasads Multiplex",
];
const queries = process.argv.slice(2).length ? process.argv.slice(2) : DEFAULT;

const km = (a, b) => {
  const rad = Math.PI / 180;
  const h = Math.sin(((b.lat - a.lat) * rad) / 2) ** 2 +
    Math.cos(a.lat * rad) * Math.cos(b.lat * rad) *
      Math.sin(((b.lng - a.lng) * rad) / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.min(1, Math.sqrt(h)));
};

let found = 0;
for (const q of queries) {
  const res = await fetch(`${URL}/functions/v1/search`, {
    method: "POST",
    headers: {
      apikey: KEY,
      Authorization: `Bearer ${KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ q, lat, lng, limit: 8, lang: "en" }),
  });
  const body = await res.json().catch(() => ({}));
  const places = body.places ?? [];
  console.log(`\n${q}  →  ${res.status}, ${places.length} results` +
    (body.source ? ` from ${body.source}` : "") +
    (body.error ? `  (${body.error})` : ""));
  for (const p of places.slice(0, 4)) {
    const d = km({ lat, lng }, p).toFixed(0).padStart(5);
    console.log(`  ${d} km  ${p.category.padEnd(12)} ${p.name}` +
      (p.subtitle ? `, ${p.subtitle}` : ""));
  }
  // "Found" = a named place (not just a street or town) within 60 km.
  const hit = places.some((p) =>
    !["street", "city", "county", "state", "country", "postcode", "suburb",
      "district", "locality"].includes(p.category) &&
    km({ lat, lng }, p) < 60
  );
  if (hit) found++;
  await new Promise((r) => setTimeout(r, 800)); // gentle on the limits
}
console.log(`\nFound a named place nearby for ${found} of ${queries.length}.`);
console.log("Copy everything above and paste it back in the chat.");

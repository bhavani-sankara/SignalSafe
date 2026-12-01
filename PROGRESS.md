# SignalSafe Progress

**Last updated:** 2026-12-01 (covers everything merged up to PR #38, plus the open work)

SignalSafe helps drivers see where mobile signal drops along a route before they go, and keeps them safe when it does. It started as a Flutter demo on mock data. It is now a real app: there's a Supabase backend, real search and routes, phone-stored emergency contacts, an SOS that calls 112 and texts your location, offline map downloads, and a network picker that reads your SIM in any country.

The one big thing still on hold is **how signal is calculated**. Signal data still comes from the mock provider behind `lib/signal/signal_provider.dart`. A real candidate (towers + reports + phone readings) is built but switched off until the team picks an approach.

All screenshots below are the latest version of each screen, taken from web builds in Chromium at phone size. Where an image shows "Before / After", the right-hand side is what's on `main` now.

---

## Where things stand

| Area | Status |
|---|---|
| Maps-style redesign (sheets, pills, motion, Drive sheet, signal chart) | ✅ Merged (#2–#11) |
| Supabase backend: accounts, trips, contacts, community, help points | ✅ Merged (#12, #14–#17) |
| Sign-in, "Not now", welcome tour | ✅ Merged (#14, #15, #38) |
| On-screen content cleanup on every screen | ✅ Merged (#26) |
| Offline-first: contacts on the phone, outbox, trips cache | ✅ Merged (#18) |
| Any-country networks in the database | ✅ Merged (#19) |
| Real search + real road routes | ✅ Merged (#20, #29, #35) |
| CI checks on every PR | ✅ Merged (#21) |
| SOS: call 112, text GPS location, pick contacts from phone | ✅ Merged (#22, #28, #33) |
| OSM help points + landmarks import | ✅ Merged (#23) |
| Push notification groundwork (server side) | ✅ Merged (#24) |
| Offline trip pack + offline map download | ✅ Merged (#25, #27, #30, #36) |
| Signal coverage v1 (candidate, off by default) | ✅ Merged, switched off (#31, #32) |
| Network picker from the SIM, all 242 countries | ✅ Merged (#34) |
| Location permission sheet + routes from real GPS | ✅ Merged (#37) |
| First-run cleanup (no demo Gachibowli/Srisailam) | ✅ Merged (#38) |
| "My network" wording when network is unknown | 🟡 Open PR #40 |
| openrouteservice moved to api.heigit.org | 🟡 Open PR #41 (fixes the live route 502) |
| Rank networks by real tower counts (OpenCellID) | 🟡 Open PR #39, waiting on a tower count from Rehaan's laptop |
| Draw maps with MapLibre (online + offline) | 🔨 In progress |
| Where online map tiles come from | ❓ Decision pending (Rehaan) |

---

## First launch

### Welcome tour and sign-in

A new user now sees the 4-card welcome tour once (Skip works), then the map. It's remembered on the phone, and signing up later doesn't repeat it (#38). Sign-in is optional: the ✕ became a **Not now** pill, and only account-only actions (posting a report, flagging one, saving a trip, setting your name) ask you to sign in, with a one-line reason (#15). SOS, contacts, SIM, theme and notifications all work signed out.

<img src="docs/progress/01-welcome-first-launch.jpg" width="420" alt="First launch before and after: welcome tour now opens once">

<img src="docs/progress/02-sign-in.jpg" width="200" alt="Sign-in screen with Not now"> <img src="docs/progress/03-welcome-tour.jpg" width="200" alt="Welcome tour card">

The sign-in screen has an animated hero (a road coloured by signal, a dead zone, pulsing masts), email + password, Google, forgot password, and a "check your inbox" state (#14). Google sign-in no longer lands on "Page Not Found" (#16), and the app connects to Supabase without any `--dart-define` (#17). `DEMO_MODE=true` still runs on mock data.

### Asking for location

The map's first open shows one short sheet explaining why we want location ("only while you're using SignalSafe"), with **Allow location** / **Not now**. The system prompt only appears after Allow. "Not now" is remembered, and the app only asks again when you do something that needs it (My location, planning a route, SOS). If Android won't prompt any more, the sheet sends you to Settings (#37).

<img src="docs/progress/04-location-permission.jpg" width="820" alt="Location permission flow: ask, allowed, search, route from your location, blocked">

---

## Map home

The header says what the app is for: "Check a route before you go / See where your network drops on the way". The four-carrier comparison, "Towers near you" and unexplained tower pins are gone. Category chips are Hospitals, Police, Fuel. Signal Check suggestions are about *you* ("How's my signal right here?"), and trip ideas only appear after you pick a destination (#26, #38).

<img src="docs/progress/05-map-home.jpg" width="420" alt="Map home sheet before and after first-run cleanup">

Layers are Dead zones, Help points and Signal reports, with no carrier chips. A place sheet shows your network's signal at that spot.

<img src="docs/progress/06-layers.jpg" width="300" alt="Map layers"> <img src="docs/progress/07-place.jpg" width="300" alt="Place sheet">

---

## Search and routes

Search finds **any place in any country**, nearest to you first (#20, #29). Before you type it shows Recent, then Nearby (within 25 km), instead of every demo place starting with Srisailam (#38).

The public Photon server started refusing us with 403s, so search moved to **Geoapify** (free plan, 3,000 requests/day, commercial use allowed) with **openrouteservice** as the automatic backup. Rehaan picked this (#35).

Picking a place fetches up to 3 real road routes from openrouteservice, and the trip now starts from **your real GPS position** instead of the old Gachibowli demo point (#37). If routes can't be fetched, search stays open and says so, so you never see the wrong roads.

<img src="docs/progress/08-search.jpg" width="420" alt="Search before and after: Nearby instead of demo places">

<img src="docs/progress/09-routes-from-gps.jpg" width="200" alt="Route starting from your location"> <img src="docs/progress/10-real-routes.jpg" width="420" alt="Real road routes drawn on the map">

> ⚠️ openrouteservice shut down its old URL on 2026-11-24, so live routes return 502 until **PR #41** (move to `api.heigit.org`) is merged and the functions are redeployed. The existing API key works with the new URL.

### Drive sheet

The title is the destination with "arrive around 3:45 PM". Carrier tabs are gone. The signal chart shows one bar per stretch of road, with dead-zone notes underneath. "Other routes" use the same mini chart, and "Coverage by network" is shown as rings (#4, #11, #26). Route options live only here, on the chips (#9). The duplicate Compare screen and the extra Share button are gone (#10).

<img src="docs/progress/11-drive.jpg" width="300" alt="Drive sheet"> <img src="docs/progress/12-drive-full.jpg" width="300" alt="Drive sheet expanded with signal chart">

### Signal Check

The chat no longer greets an empty name or offers trip questions when there's no trip (#38). With PR #40, when we can't read the SIM and you haven't picked a network, it says "my network" instead of assuming Jio.

<img src="docs/progress/13-signal-check.jpg" width="420" alt="Signal Check chat before and after"> <img src="docs/progress/14-signal-check-unknown-network.jpg" width="200" alt="Signal Check with unknown network (PR #40)">

---

## Trips

Trip cards are shorter, with a static map fitted to the route. The signal strip and "low/no signal" note moved to trip Details under "Signal along the drive" (#11, #26). Saving a route for offline now really downloads the map along it (see Offline below).

<img src="docs/progress/15-trips.jpg" width="300" alt="Trips"> <img src="docs/progress/16-trip-details.jpg" width="300" alt="Trip details">

---

## Safety and SOS

Emergency contacts are **stored on the phone first**. They survive restarts and sign-out, and back up to your account when you sign in, matched by phone number so there are no duplicates (#18). You can pick contacts straight from the phone's contact list, and saving a contact no longer crashes (#33).

Holding **SOS** opens a full SOS screen with two separate actions (#28):

1. **Call 112** (or the right number for your country, from the region data).
2. **Text your location** to every emergency contact, "call first" person first. The text always has GPS coordinates and a Maps link. It adds "Near: 400 m NE of …" from the landmark lookup when there's internet (#22, #23), or the last known landmark and how long ago when there isn't. It opens the phone's messages app with everything filled in, and **the app never claims a text was delivered**.

If there's no GPS, it says why (location off, permission blocked, no fix) and offers *Try again*.

<img src="docs/progress/17-safety.jpg" width="260" alt="Safety screen"> <img src="docs/progress/18-sos.jpg" width="420" alt="SOS screen: call 112 and text location"> <img src="docs/progress/19-sos-no-location.jpg" width="420" alt="SOS when location is not allowed">

---

## Community

The report text is the headline, with network, tech and time as a meta line and an agree %. Rows show your network only and say where they are ("Near Dornala · 157 km"). Reports load for everyone and refresh live. Posting and flagging need an account, and the database limits posting to 10 an hour and hides a report after 3+ "outdated" votes (#7, #12, #14, #26).

<img src="docs/progress/20-community.jpg" width="300" alt="Community"> <img src="docs/progress/21-report-form.jpg" width="300" alt="Report signal form">

---

## Profile and your network

Profile is grouped into cards (#8). Settings nobody read ("How you travel", "Pick routes by", the duplicate route toggles) are gone (#8, #9). Sign in, sign out and delete account are here, and so is "How SignalSafe works" to replay the tour.

<img src="docs/progress/22-profile.jpg" width="420" alt="Profile before and after">

**Your network** now comes from the SIM (#34). On Android the app reads the SIM's network code, name and country, with no permission needed. If the SIM can't be read (iPhone, web, no SIM), it says so plainly. The picker shows the country's main networks as a short list, plus a searchable **Other network** that covers **all 242 countries**, generated from public datasets along with each country's emergency numbers.

<img src="docs/progress/23-network-picker.jpg" width="820" alt="Network picker: short list and searchable Other network">

<img src="docs/progress/24-network-countries.jpg" width="820" alt="Network picker for different countries">

---

## Backend (Supabase, Mumbai region)

Setup steps are in `supabase/README.md`.

- **Accounts (#12, #14):** profiles, saved places (one Home, one Work), trips, recent searches (deduped, capped at 20), emergency contacts, `delete_my_account()`. Every table has row-level security. `lib/backend/sync.dart` keeps the app and database in step, sending only what changed.
- **Offline-first (#18):** a small on-phone store (SharedPreferences) for contacts, an outbox and a trips cache. A failed write is queued only when the failure is "no signal", not when the server rejects it. (Drift comes in later, when offline trip packs need a real database.)
- **Any-country networks (#19):** the database accepts any mobile network code (MCC-MNC, e.g. `234-15`), plus the four old Indian names.
- **Search + route functions (#20, #35):** API keys stay on the server. Route lines are thinned to at most 400 points to save bytes on weak signal.
- **SOS helpers (#22):** `describe_location` gives "350 m N of Sri Bhramaramba temple" (well-known places beat closer obscure ones), plus nearest help **by road**, not as the crow flies.
- **OSM import (#23):** `tool/import_osm_pois.py` loads hospitals, police, fuel, pharmacies, mechanics and landmarks from an OSM extract. It runs on a laptop because the extract is too big for the cloud.
- **Push groundwork (#24):** device tokens and an FCM v1 function that alerts people whose saved trip passes within 3 km of a new no-signal report. It needs a Firebase project before it does anything.
- **Offline trip pack (#25):** one compact reply per route with help points in driving order, landmarks and recent reports, so a trip carries what it needs.
- **CI (#21):** every PR runs `flutter analyze`, `flutter test`, the database tests (Postgres + PostGIS) and the function tests.

### Offline maps (#27, #30, #36)

The whole world map is one PMTiles file (Protomaps' OpenStreetMap build, ~120 GB) on plain file storage. Before a trip the phone works out every tile within 5 km of the route, reads only the file's index to show the exact size ("38 MB download"), then fetches just those tiles and packs them into its own small file. "Save this route for offline" on the directions sheet walks through this with progress and cancel, and only marks the trip saved once the map is really on the phone. #36 fixed the web build (a 64-bit hash that JavaScript can't represent).

What's missing: actually **drawing** the saved vector map. `flutter_map`'s vector plugin clashes with our dependencies, which is why the MapLibre switch is in progress (below). It also needs `MAP_TILES_URL` once the world file is hosted.

### Signal coverage v1 (candidate, off by default) (#31, #32)

The map is cut into ~1.2 km squares. Each square and network gets a score and a confidence, blended from OpenCellID towers (a guess), community reports from the last 30 days, and opt-in phone readings. Squares with no data are **unknown**, never "no signal". The app side only runs with `--dart-define=SIGNAL_SOURCE=coverage`. Close these and nothing else breaks. The signal approach is still the team's call.

---

## In progress and waiting

- **PR #40, "my network" wording:** ready for review.
- **PR #41, openrouteservice URL:** ready for review. Live routes are broken until it's merged and the `route` / `nearest-help` / `search` functions are redeployed.
- **PR #39, network ranking by OpenCellID:** built and tested with a fake export. The cloud can't reach opencellid.org, so the tower count has to run on Rehaan's laptop. Then the network order gets regenerated (e.g. the US comes out Verizon, T-Mobile, AT&T).
- **MapLibre switch:** replacing `flutter_map` with `maplibre_gl` so one map source draws both online and downloaded maps (style, route lines, markers, camera). It's being built on a branch and tested with a small local map file.
- **Map tile hosting (decision for Rehaan):** today the map loads from `tile.openstreetmap.org`, whose rules forbid heavy app use, so it can't ship. The recommended option is our own world map on Cloudflare R2 for online *and* offline (about $2–5/month to start, one ~15-minute setup). The alternatives are Protomaps' hosted API (non-commercial and bans navigation use), MapTiler ($30/month+, different look offline), or keeping OSM temporarily.

## Known gaps

- Signal data is still the mock provider until the signal approach is decided.
- Push notifications need a Firebase project.
- Add stops and Share on the Drive sheet aren't wired up yet.
- The OSM help-point import has to be run on a laptop and loaded into Supabase.
- SIM reading has only been checked in tests and web builds, not on a real Android phone yet.
- Dark theme contrast and reduced-motion handling haven't had a device-level review.
- `README.md` still describes a generic Flutter starter.

## Earlier history (before 2026-11-27)

The original demo got several UI passes on 2026-11-15/16: a non-map UX pass, a light reference-led refresh, a Material 3 iteration, and an active-navigation screen with a next-turn banner and a docked route summary. That work was the base for the Maps-style redesign in #2, which added spring sheets, staged modal sheets, camera glides and skeleton loaders (`lib/theme/motion.dart`, `lib/widgets/spring_sheet.dart`, `lib/widgets/staged_sheet.dart`).

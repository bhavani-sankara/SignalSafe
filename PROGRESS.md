# SignalSafe Progress

**Last updated:** 2026-12-15 (reviewed against the current `main` branch and merged PRs; deployment and device testing are tracked separately)

SignalSafe helps drivers see where mobile signal drops along a route before they go, and keeps them safe when it does. It started as a Flutter demo on mock data. It is now a real app: there's a Supabase backend, real search and routes, phone-stored emergency contacts, an SOS that calls 112 and texts your location, offline map downloads and rendering, GPS-based navigation with spoken directions, route/place sharing, and a network picker that reads your SIM in any country.

**Product priority** · Historical signal coverage comes first. The main app uses the offline TRAI snapshot for newly planned routes and shows unknown where readings are missing. Model calibration is a separate research activity. Next priorities are historical data quality, consent and withdrawal, push notifications, live location sharing, web voice search and device validation. The AI chatbot API comes last. See [coverage implementation](docs/signal-coverage.md#historical-route-coverage).

The screenshots below are historical progress snapshots from web builds in Chromium at phone size (mostly from the December 1 update). They illustrate the redesign but may not match current `main` pixel for pixel.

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
| "My network" wording when network is unknown | ✅ Merged (#40) |
| openrouteservice endpoint migration and automatic Supabase deployment | ✅ Merged (#41, #46, #49, #50, #73); live deployment not rechecked here |
| Rank networks by real tower counts (OpenCellID) | ✅ Merged (#39) |
| Network identification and roaming emergency numbers | ✅ Merged (#43) |
| Draw maps with MapLibre (online + offline) | ✅ Merged (#47) |
| Online and offline map tiles from OpenFreeMap | ✅ Merged (#51) |
| Search/routing error handling, caching and quota protection | ✅ Merged (#45, #48, #59, #69, #70) |
| UI polish, dark-mode fixes and bundled fonts | ✅ Merged (#52, #56, #68, #71) |
| Offline sync, startup robustness, contacts and account email confirmation | ✅ Merged (#53, #54, #57, #60, #62) |
| Crash reporting groundwork, release signing and Android toolchain | ✅ Merged (#55, #63, #64); crash reporting needs configuration |
| Saved trip/place data and cleaner cards | ✅ Merged (#65) |
| Supabase project migration and keepalive | ✅ Merged (#61, #72) |
| Custom origin, route/place sharing, live GPS navigation and spoken directions | ✅ Implemented on main; device validation still needed |
| Voice search (Android) | 🟡 Implemented. Physical-device validation pending. |
| Automatic rerouting | 🟡 Implemented. Physical-device validation pending. |
| Multi-stop routing | 🔴 Pending |
| Route avoidance preferences (tolls/highways/ferries) | 🔴 Not implemented in route API |
| Client push notification integration | 🟡 Backend groundwork only; Firebase setup pending |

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

**PR #41** moved the functions to `api.heigit.org`. Automatic Supabase deployment after merges is implemented (#46, #49, #50, #73); live function health was not independently checked in this review. The route API supports car/bike and alternatives where allowed; long trips avoid unnecessary alternative-route requests (#48). Search/routing errors and caching have also been improved (#45, #69, #70).

The origin can be changed in the directions UI. Route sharing opens the native share sheet with a directions link; place sharing works from the place sheet, with a copy fallback. Tapping map places and long-pressing to drop a pin are supported (#71). Voice search opens Android's installed speech recognizer from the map or the search screen and sends recognized text through the existing editable place search. No destination is chosen automatically. Web and other platforms retain typed search. The speech provider may require internet; SignalSafe receives text only. Intermediate stops and route-avoidance preferences are not supported by the current route API.

### Active navigation

Live navigation uses GPS position updates, route progress matching, real turn instructions and text-to-speech. When GPS consistently shows the driver is off route, navigation pauses old instructions and automatically requests a new route from the current location to the same destination. Requests are debounced, limited to one at a time and at least 30 seconds apart. The old route is retained if the request fails; no ETA is shown while off route. If connectivity returns, the next eligible GPS fix triggers another attempt. The navigation screen also includes a demo/simulation mode. Validate live GPS, spoken instructions and offline behavior on physical devices before release.

### Drive sheet

The title is the destination with "arrive around 3:45 PM". Carrier tabs are gone. The signal chart shows one bar per stretch of road, with dead-zone notes underneath. "Other routes" use the same mini chart, and "Coverage by network" is shown as rings (#4, #11, #26). Route options live only here, on the chips (#9). The duplicate Compare screen and the extra Share button are gone (#10).

<img src="docs/progress/11-drive.jpg" width="300" alt="Drive sheet"> <img src="docs/progress/12-drive-full.jpg" width="300" alt="Drive sheet expanded with signal chart">

### Signal Check

The chat no longer greets an empty name or offers trip questions when there's no trip (#38). PR #40 is merged: when we can't read the SIM and you haven't picked a network, Signal Check says "my network" instead of assuming Jio.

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

MapLibre now draws the online and offline vector maps (#47), using OpenFreeMap's OpenStreetMap tiles (#51). The phone estimates and downloads the tiles within 5 km of a route into a local PMTiles file, subject to the 3,000-tile and 50 MB limits. The saved tiles are rendered when available; otherwise the app uses OpenFreeMap online. Fonts and map icons are bundled for offline use. The web build can display online maps but cannot save trip maps.

No self-hosted world map is required with the current default. `MAP_TILES_URL` can override the TileJSON source if needed. See [docs/offline-maps.md](docs/offline-maps.md) for implementation details and download limits. Physical-device offline download/rendering tests remain to be confirmed.

### Signal coverage v1 (candidate, off by default) (#31, #32)

The map is cut into ~1.2 km squares. Each square and network gets a score and a confidence, blended from OpenCellID towers (a guess), community reports from the last 30 days, and opt-in phone readings. Squares with no data are **unknown**, never "no signal". The app side only runs with `--dart-define=SIGNAL_SOURCE=coverage`. Close these and nothing else breaks. The signal approach is still the team's call.

---

## In progress and waiting

### Signal-data-dependent work

- Refresh the historical TRAI snapshot and verify new route summaries. Keep model outputs separate from measurements.
- Validate coverage accuracy, confidence, dead-zone predictions and network comparisons against real measurements before treating them as reliable.
- Signal-based push alerts ultimately need reliable report/coverage inputs; the delivery infrastructure can be implemented independently.

### Pending work independent of the signal dataset

| Feature | Current state / remaining work |
|---|---|
| Voice search | Android implementation in [voice_search.dart](lib/features/map/voice_search.dart) is ready for device testing (recognition, cancellation, missing provider and network errors). Web voice input is not implemented. |
| Multi-stop routing | [Route function](supabase/functions/route/index.ts) accepts only origin and destination. Add waypoints and a stop editor. |
| Automatic rerouting | Implemented in [navigation_screen.dart](lib/features/navigation/navigation_screen.dart) with [reroute gating](lib/features/navigation/reroute_gate.dart). Needs physical-device validation, including weak/no connectivity, stale responses and returning to the original route. |
| Route avoidance preferences | The route API does not pass avoidance options. Add supported options and UI for tolls, highways and ferries. |
| Push notifications | [Client groundwork](lib/backend/push.dart) and server-side notification logic exist; Firebase configuration, token registration and device delivery remain pending. |
| Live location sharing | Backend repository and RPC groundwork exist. End-to-end location updates, link lifecycle and viewer behavior need verification; ordinary route/place sharing is already implemented. |
| Help tour | PR #66 (real recordings and guided help) was open at review time; PR #74 (handoff documentation) was also open. |

### Deployment and release validation

- Confirm the OSM help-point/landmark import is loaded into the current Supabase project; source code alone cannot verify the live dataset.
- Confirm production search, routing and nearest-help functions are healthy after the endpoint and Supabase project migrations.
- Test SIM identification, roaming emergency numbers, live GPS navigation, voice guidance, SOS and contact picking on real Android devices (and supported iOS flows where applicable).
- Test offline trip downloads and rendering with connectivity disabled, including missing tiles and download limits.
- Review dark-theme contrast, reduced motion and accessibility on physical devices; UI polish has already been merged.
- Configure and verify Sentry crash reporting if required; the integration is present but needs configuration.

## Route coverage handoff

In local debug builds, planned routes use the per-carrier profiles in `MockSignalProvider.previewLevel` when the mock provider is active. These are sample values only. Do not use them for travel decisions. When measured data arrives, replace the preview branch in `journeyFromPlanned` with the real provider, preserve missing coverage as unknown, and refresh saved route snapshots. Verify the same carrier and distance boundaries in Directions, Drive and the chart.

## Known gaps

The signal provider still uses mock data by default. Android voice search and automatic rerouting need physical-device validation. Web voice search, multi-stop routing, route avoidance and client push delivery remain pending. Route and place sharing, custom starting locations, MapLibre and offline map rendering are implemented.

## Earlier history (before 2026-11-27)

The original demo got several UI passes on 2026-11-15/16: a non-map UX pass, a light reference-led refresh, a Material 3 iteration, and an active-navigation screen with a next-turn banner and a docked route summary. That work was the base for the Maps-style redesign in #2, which added spring sheets, staged modal sheets, camera glides and skeleton loaders (`lib/theme/motion.dart`, `lib/widgets/spring_sheet.dart`, `lib/widgets/staged_sheet.dart`).

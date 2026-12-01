# SignalSafe

**See where your mobile signal drops before you drive, and stay safe when it does.**

SignalSafe is a Flutter app for drivers on remote roads. You pick a destination and it shows real road routes, how signal holds up along each one, and where the dead zones are. The help points along the way are on the map too. If something goes wrong, SOS calls the emergency number and texts your GPS location to your contacts, even with no account and patchy signal.

📈 **What's done so far, with screenshots of every screen:** [PROGRESS.md](PROGRESS.md)

<img src="docs/progress/05-map-home.jpg" width="420" alt="Map home"> <img src="docs/progress/18-sos.jpg" width="420" alt="SOS screen">

## Features

- **Map home and Signal Check.** A Maps-style map with a draggable sheet, plus help-point chips (Hospitals, Police, Fuel) and layers for dead zones, help points and signal reports. Signal Check answers questions like "Where does my network drop near me?"
- **Search anywhere.** Place search works in any country, nearest to you first. It uses Geoapify, with openrouteservice as the backup.
- **Real routes from your GPS.** You get up to 3 road routes from openrouteservice, starting from your real location. The Drive sheet shows a signal chart for each stretch of road, dead-zone notes, and coverage for each network.
- **SOS.** It calls 112 (or your country's number) and texts your location to your emergency contacts, with a "near X" landmark when it can find one. It opens your messages app with the text ready to send and never claims a text was delivered.
- **Emergency contacts on the phone.** Contacts are picked from your phone's contact list and stored on the phone first. They survive restarts and sign-out, and back up to your account when you're signed in.
- **Your network from the SIM.** On Android the app reads your SIM's network. A picker covers networks and emergency numbers for all 242 countries.
- **Community reports.** Drivers report signal on a road and vote reports up or flag them as outdated. Reports refresh live.
- **Offline maps.** You can save the map along a route (about 5 km either side) to your phone before a trip.
- **Accounts are optional.** Sign-in (email or Google) is only needed to post reports, save trips or set your name. SOS, contacts and everything else work signed out.

> **Still to come:** real signal data. Signal currently comes from a mock provider behind `lib/signal/signal_provider.dart`, while the team decides how signal should be calculated. Drawing the saved offline maps (MapLibre), hosting the map tiles, and push notifications are also in progress. See [PROGRESS.md](PROGRESS.md#in-progress-and-waiting).

## Tech

| Part | What's used |
|---|---|
| App | Flutter (Dart `^3.13`), Riverpod, go_router, flutter_map, Phosphor icons |
| Backend | [Supabase](https://supabase.com) (Postgres + PostGIS, Auth, Realtime, Edge Functions), Mumbai region |
| Search | [Geoapify](https://www.geoapify.com) autocomplete (free plan), openrouteservice Pelias as the backup |
| Routes | [openrouteservice](https://openrouteservice.org) at `api.heigit.org` |
| Offline maps | One world [PMTiles](https://docs.protomaps.com/pmtiles/) file (Protomaps OSM build); the phone downloads only the tiles along the trip |
| CI | GitHub Actions: `flutter analyze`, `flutter test`, database tests, function tests on every PR |

## Run the app

You need [Flutter](https://docs.flutter.dev/get-started/install) (stable).

```sh
flutter pub get
flutter run
```

A plain `flutter run` connects to the hosted SignalSafe Supabase project. Its URL and publishable key are built into `lib/backend/backend_config.dart`. The publishable key is meant to ship in apps. The secret key never goes in the app.

Useful `--dart-define` options:

| Option | What it does |
|---|---|
| `DEMO_MODE=true` | Runs offline on the bundled mock data, with no backend at all |
| `SUPABASE_URL=…` + `SUPABASE_ANON_KEY=…` | Points the app at a different Supabase project |
| `MAP_TILES_URL=…` | The world PMTiles file to download offline maps from (needed for offline maps) |
| `SIGNAL_SOURCE=coverage` | Uses the signal coverage v1 candidate instead of the mock (off by default) |
| `COUNTRY=US` | Pins the country, for previews and tests |
| `FAKE_SIM=234-15\|Vodafone UK\|GB` | Pretends there's a SIM, for web previews where none can be read |

For a web build, use `flutter build web --release`.

## Backend setup

The full guide is in [supabase/README.md](supabase/README.md). It covers creating the project, running migrations, Google sign-in, push notifications and the OSM import. The short version for the server functions follows.

The `search`, `route` and `nearest-help` Edge Functions hold the API keys, so the keys never ship in the app. Set the secrets once, then deploy:

```sh
npx supabase secrets set ORS_API_KEY=<key> --project-ref qklgdscmtmfbgcfstyha
npx supabase secrets set GEOAPIFY_API_KEY=<key> --project-ref qklgdscmtmfbgcfstyha
npx supabase functions deploy route search nearest-help --project-ref qklgdscmtmfbgcfstyha
```

- **`ORS_API_KEY`**: a free key from [account.heigit.org](https://account.heigit.org). openrouteservice moved from `api.openrouteservice.org` to **`api.heigit.org`** (the old host returns 410 Gone since 2026-11-24). Existing keys work on the new host, and the functions already use it. `ORS_URL` / `PELIAS_URL` override the hosts, for example when self-hosting.
- **`GEOAPIFY_API_KEY`**: a free key from [myprojects.geoapify.com](https://myprojects.geoapify.com) (3,000 requests/day).

After changing a migration, run `npx supabase db push`.

## Tests

```sh
flutter analyze
flutter test                                              # app
./tool/test_db.sh                                         # database (needs Postgres + PostGIS)
node --experimental-strip-types tool/test_functions.mjs   # server function helpers
```

CI runs all of these on every pull request.

## Project layout

| Path | What's there |
|---|---|
| `lib/features/` | Screens: map (search, Drive sheet), navigation, trips, safety, SOS, community, profile, sign-in, welcome tour, Signal Check |
| `lib/backend/` | Supabase repositories, sync, routes/search client, offline pack |
| `lib/core/` | On-phone store, SIM reading, regions and emergency numbers |
| `lib/maps/` | Offline maps: tile maths, PMTiles writer and downloads |
| `lib/signal/` | `SignalProvider` interface (mock today, coverage candidate behind a flag) |
| `supabase/` | Migrations, seed, database tests, Edge Functions |
| `tool/` | Import scripts (OSM help points, OpenCellID), region data builder, test runners |
| `docs/` | [Offline maps](docs/offline-maps.md), [signal coverage](docs/signal-coverage.md), progress screenshots |

## Data and attribution

Map data and places are from © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors. Search is powered by [Geoapify](https://www.geoapify.com) and routing by [openrouteservice](https://openrouteservice.org) (HeiGIT). Tower data comes from [OpenCellID](https://opencellid.org) (CC BY-SA 4.0).

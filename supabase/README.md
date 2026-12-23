# Signal Safe backend (Supabase)

This folder is the whole backend for everything that **doesn't** depend on how signal is calculated:
accounts, profiles, saved places, trips, recent searches, emergency contacts, community reports and
votes, help points (hospitals, police, fuel, recovery points) and live trip sharing.

The signal engine comes later. The app reads signal only through `lib/signal/signal_provider.dart`,
so whatever approach the team picks will replace `MockSignalProvider` there, and nothing else
needs to change.

## What's in here

| Path | What it is |
| --- | --- |
| `migrations/…_accounts.sql` | Profiles (made automatically at sign-up), saved places, trips, recent searches (max 20), emergency contacts, delete-my-account |
| `migrations/…_community.sql` | Reports, votes, vote counting, auto-hide when 3+ people say "outdated", 10 reports/hour limit, `reports_in_view` |
| `migrations/…_help_points_and_sharing.sql` | Help points + `nearest_pois` / `pois_along_route`, live share links + `get_live_share` |
| `seed.sql` | The demo help points and reports from `assets/mock/catalog.json` (regenerate with `python3 tool/gen_seed.py`) |
| `tests/database_test.sql` | Checks every security rule: Bob can't see Alice's trips, nobody can fake vote counts, and so on |

Every table has **Row Level Security** on. That means Postgres itself refuses rows that aren't
yours, so the app can talk to the database directly and it's still safe. The "anon key" that
ships inside the app can only do what these rules allow.

## Set up a Supabase project (one time, about 10 minutes)

1. Create a free project at [supabase.com](https://supabase.com). Pick the **Mumbai (ap-south-1)**
   region so it's close to your users.
2. Install the Supabase CLI: `npm install -g supabase` (or `brew install supabase/tap/supabase`).
3. From the repo root, link and push:
   ```sh
   supabase login
   supabase link --project-ref <your-project-ref>   # from the project URL
   supabase db push                                 # runs everything in migrations/
   psql "$(supabase db url)" -f supabase/seed.sql   # optional demo data
   ```
4. In the dashboard under **Authentication → Providers**, email is on by default. For Google,
   add your OAuth client ID and secret there.
5. Copy the **Project URL** and **anon public key** from **Project Settings → API**.

## Run the app against it

Plain `flutter run` (or the Run button in your editor) connects to the hosted SignalSafe
project. Its URL and publishable key are built into `lib/backend/backend_config.dart`. The
publishable key is meant to ship in apps; the secret / service_role key must never go there.

To use a different Supabase project:

```sh
flutter run \
  --dart-define=SUPABASE_URL=https://<ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<publishable key>
```

To run offline on the bundled mock data (**demo mode**):

```sh
flutter run --dart-define=DEMO_MODE=true
```

## Test the database locally

You need Postgres 15+ with PostGIS (`sudo apt install postgresql-16-postgis-3`). Then:

```sh
./tool/test_db.sh
```

It spins up a throwaway database, runs the migrations, the seed and the tests, and deletes it
again. You should see `All database tests passed.` With Docker and the Supabase CLI,
`supabase start` and `supabase db reset` give you a full local Supabase instead.

## Using it from Flutter

Repositories live in `lib/backend/repositories.dart` and are handed out by Riverpod
(`lib/backend/backend.dart`). Each provider is `null` in demo mode:

```dart
final trips = ref.read(tripsRepositoryProvider);
if (trips != null) {
  final saved = await trips.all(kind: 'saved');
}
```

Locations go in as `LatLng`; the tables also expose plain `lat`/`lng` columns because the API
returns geography as binary.

## How the screens use it

`lib/backend/sync.dart` keeps the app's in-memory `Session` and the database in step, so the
screens didn't need rewriting:

- **Sign in** (`/sign-in`, from Profile or when posting a report): email + password, or Google.
  Signing in loads your profile, trips, contacts and recent searches.
- **After that**, every change a screen makes (add a contact, rename a trip, dark mode, post a
  report, flag one as outdated) is compared with the last version and only the difference is sent.
- **Signed out**, the app still works: reports and help points load for everyone, and anything
  you add is saved to your account when you sign in. Signing out clears personal data from the
  phone.
- **Safety → Emergency services** asks `pois_along_route` for the selected route.

### Turning on Google sign-in and email links

1. Dashboard → **Authentication → URL Configuration** → add `signalsafe://login-callback` to
   Redirect URLs (the app's deep link, already in `AndroidManifest.xml`).
2. Dashboard → **Authentication → Sign In / Providers → Google**: paste a client ID and secret
   from Google Cloud Console (OAuth client, type "Web application", authorised redirect URI
   `https://<ref>.supabase.co/auth/v1/callback`).

### Confirmation emails (Brevo, free)

New accounts confirm their email before they can sign in (`enable_confirmations = true`).
Supabase's built-in mailer only sends a couple of emails an hour, and only to your own team, so
the hosted project sends through **Brevo**'s free SMTP (300 emails a day, no card):

1. brevo.com → sign up → **Senders, Domains & Dedicated IPs → Senders**: add and verify the
   address emails come from (name "SignalSafe").
2. **SMTP & API → SMTP**: note the SMTP login and generate an SMTP key.
3. Supabase dashboard → **Authentication → Emails → SMTP Settings**: host `smtp-relay.brevo.com`,
   port `587`, username = the SMTP login, password = the SMTP key, sender = the verified address.
   The key lives only there, never in this repo.
4. **Authentication → Emails → Templates → Confirm signup**: subject "Confirm your SignalSafe
   account", body = `supabase/templates/confirmation.html`.
5. Redirect URLs must include `signalsafe://login-callback` (step 1 above), so the link opens
   the app and signs the person in.
6. **Authentication → Sign In / Providers → Email**: turn on **Confirm email** (last, once a
   test email arrives).

The app already handles it: after sign-up it shows "check your email", and signing in before
confirming says so. Sending from a free-mail address (no domain of our own) works, but some
inboxes may file it under spam; a domain with SPF/DKIM in Brevo fixes that later.

## Server functions: routes and place search

Two Edge Functions live in `supabase/functions/`. The app calls them through
`lib/backend/places_and_routes.dart`.

| Function | What it does | Needs |
| --- | --- | --- |
| `search` | Type-as-you-go place suggestions from Geoapify (OpenStreetMap data), falling back to openrouteservice when Geoapify is down or out of quota. Works in any country; results near you rank first. | `GEOAPIFY_API_KEY` (free plan). Uses `ORS_API_KEY` for the fallback. |
| `route` | Car and bicycle use openrouteservice with Geoapify fallback. Motorbike, scooter and transit use Geoapify directly. | `ORS_API_KEY` and `GEOAPIFY_API_KEY` |
| `nearest-help` | Hospitals, police, fuel… nearest **by road** (one ORS matrix call), fastest first. Falls back to straight-line order without a key. | The same ORS key |

The database function `describe_location(lat, lng)` turns a spot into "400 m NE of Sri
Bhramaramba temple" for SOS messages, using landmarks in `pois` (imported from OSM).

Keys stay on the server, never in the app. Setting a key is a one-time step (from the repo folder):

```sh
npx supabase secrets set ORS_API_KEY=<your key> --project-ref kpuzcbwuhvngebbixgbc
npx supabase secrets set GEOAPIFY_API_KEY=<your key> --project-ref kpuzcbwuhvngebbixgbc
```

Deploying the functions themselves happens automatically after a merge (see
[Automatic deploys](#automatic-deploys)). By hand, if you ever need it:
`npx supabase functions deploy route search nearest-help --project-ref kpuzcbwuhvngebbixgbc`.

These functions take signed-out calls too (`verify_jwt = false` in `config.toml`): people plan
routes and search before making an account, and the app's publishable key isn't a JWT anyway.
Instead they protect themselves with shared limits (`_shared/limits.ts`, counted in
`public.api_usage` through `take_api_calls()`, the same numbers for every server copy):

| | Per address | Shared daily budget (free plan cap) |
| --- | --- | --- |
| `route` | 20 a minute, 300 a day | 1,800 ORS directions (2,000) and 2,700 Geoapify credits (3,000) shared with search |
| `search` | 90 a minute, 2,000 a day | Shared Geoapify credits, then 900 ORS geocodes (1,000) |
| `nearest-help` | 30 a minute, 500 a day | 450 ORS matrices (500) |

Deploy the `route` function before rolling out the updated app. It returns the requested
`mode` with the routes so the client can reject unconfirmed non-car responses from older
deployments. Supported road modes are `car` (default), `motorcycle`, `scooter` and `bicycle`.
The old `bike` parameter still selects a bicycle. Only car routes can avoid tolls and
highways. All four road modes support intermediate stops and ferry avoidance.

The `transit` mode returns an uncached `itinerary` with passenger instructions or null
if no transit leg is present. Where scheduled transit is missing, a second budgeted
request checks mapped public transport and marks any result as estimated.
Transit accepts two endpoints without stops or road options.
Geoapify's `bus` mode is for bus drivers and is never used for passenger directions.

The address is Cloudflare's `cf-connecting-ip`, else the **last** `x-forwarded-for` entry: a
client can write anything at the front of that header. `nearest-help` answers SOS, so a limit
never refuses it: it just answers in straight-line order. If the counter can't be reached,
calls go through (each server copy still has its own quick limit). Tests:
`tool/test_functions.mjs`, `tool/test_limits.mjs`, `tool/test_function_limits.mjs`.

## Importing hospitals, fuel and landmarks from OpenStreetMap

`tool/import_osm_pois.py` reads an `.osm.pbf` extract on your computer and uploads help points
and landmarks into `pois` (they power "nearest hospital" and the "near X" line in SOS messages):

```sh
pip install osmium requests
python tool/import_osm_pois.py southern-zone-latest.osm.pbf --dry-run   # just count
set SUPABASE_URL=https://kpuzcbwuhvngebbixgbc.supabase.co
set SUPABASE_SECRET_KEY=sb_secret_...    # Project Settings → API Keys; never commit or share
python tool/import_osm_pois.py southern-zone-latest.osm.pbf
```

For a country-wide import, verify the extract checksum, then run
`python tool/import_osm_pois.py india.osm.pbf --essentials --dry-run --csv india-help.csv`.
This selects hospitals, police, fuel, mechanics, pharmacies, named cities,
towns, railway stations/halts and bus stations. It handles nodes and ways.
The CSV option never uploads. Keep the extract and CSV outside Git.
Check database usage with `select pg_database_size(current_database()), pg_total_relation_size('public.pois');`
and allow space for indexes. For an empty table, import the CSV into
`public.pois` with the dashboard. For updates use the script with
`--essentials` and the project credentials, without CSV or dry-run flags.
Upserts do not remove places absent from later extracts.

The map asks `nearest_pois` for the ten closest help points within 60 km.
A category selection uses `nearest-help` for road times, falling back to
straight-line distances if routing is unavailable. No fix means no query.

Re-running the API upload updates the same rows. Tests: `python3 tool/test_import_osm_pois.py`.

## App integration

Search and Trips use saved places, including Home and Work. Drive fetches
route geometry and turn instructions from the route function. Signal
estimates still use the configured signal source, which defaults to the
bundled sample data. They do not measure current reception.

## Remaining work

- **Base map tiles:** PMTiles built from the OSM south extract, for offline maps.
- **Offline outbox:** a local Drift database that queues reports and saves until signal returns.
- **Push notifications in the app:** the server side is ready (see below); the app still needs
  the `firebase_messaging` package and your Firebase project.

## Push notifications (server side)

`device_tokens` + `register_device()` / `unregister_device()` know which phones to reach.
When someone reports weak or no signal, `push-report-alert` tells people whose **saved trip**
passes within 3 km (if their blackspot alerts are on). To switch it on:

1. Firebase console → create a project → Project settings → Service accounts → **Generate new
   private key** (a JSON file). Keep it secret.
2. `npx supabase secrets set FCM_SERVICE_ACCOUNT="$(cat service-account.json)" --project-ref kpuzcbwuhvngebbixgbc`
3. `npx supabase functions deploy push-report-alert --project-ref kpuzcbwuhvngebbixgbc`
4. Dashboard → Database → Webhooks → new: table `reports`, event Insert, type Supabase Edge
   Functions, function `push-report-alert`. Keep the **Authorization** header the dashboard
   adds (the service-role key): the function refuses any caller without it, so nobody can
   send pushes by calling it directly. If your webhook can't send that key, set a random
   `PUSH_WEBHOOK_SECRET` secret and add an `x-webhook-secret` header with the same value.

The function only takes the report's id from the webhook. What the push says comes from the
database row, each report alerts at most once (`reports.alerted_at`), and only within 15
minutes of being posted.

Seeded reports start with pretend vote counts (from the mock "agreement"). The first real vote
on one recounts it from real votes only.

## Keeping the free project awake

Supabase pauses a free project after 7 days without activity. `.github/workflows/keep-alive.yml`
reads one help point every Monday and Thursday so that never happens. If a run goes red, GitHub
emails the repo owner: open the Supabase dashboard and press **Restore project**. GitHub turns off
scheduled workflows in a repo with no commits for 60 days; Actions → **Keep Supabase awake** →
**Enable workflow** turns it back on.

## Automatic deploys

`.github/workflows/deploy-supabase.yml` ships the backend after every merge to `main`, once
the **Checks** workflow has passed. It compares the merged code with the last successful
deploy and:

- runs `supabase db push` if anything in `migrations/` is new (it prints the list first, never
  sends `seed.sql`, and stops with an error if the live database has a migration this repo
  doesn't know about);
- deploys only the Edge Functions whose folder changed (all of them if `functions/_shared/` or
  `config.toml` changed);
- does nothing if `supabase/` didn't change.

If the tests fail, nothing is deployed. Actions tab → **Deploy Supabase** → **Run workflow**
deploys every function and any pending migration by hand.

One-time setup: two repository secrets in GitHub (Settings → Secrets and variables →
Actions → New repository secret):

| Secret | Where to get it |
| --- | --- |
| `SUPABASE_ACCESS_TOKEN` | supabase.com → avatar → Account preferences → Access Tokens → Generate new token |
| `SUPABASE_DB_PASSWORD` | the database password set when the project was created (Project Settings → Database → Reset database password if it's lost) |

Still by hand: adding or changing **function secrets** (`supabase secrets set ...`, such as a new
API key), **deleting** a function, and dashboard-only settings (auth providers, webhooks).
Migrations must stay backwards compatible: the app people already have installed keeps calling
the old tables and RPCs after the deploy.

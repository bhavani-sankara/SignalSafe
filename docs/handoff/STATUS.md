# SignalSafe: status, open work and decisions

Snapshot as of **2026-12-14**. `main` = `9d71c15` (last change 2026-12-04, PR #73). Nothing has been
merged since. Read [HANDOFF.md](HANDOFF.md) first for the rules and architecture.

Bug findings below come from a read-only code review of `main @ 9d71c15` on 2026-12-05/06. Since
`main` hasn't changed, they still apply, but they were found by reading code, not all reproduced on
a phone. Confirm each (reproduce / write a failing test) before fixing, per the root-cause rule.

---

## 1. What's built and merged

| Area | Status | PRs |
|---|---|---|
| Google-Maps-inspired redesign: spring sheet (peek/half/full), staged modals, pills, Drive sheet with per-stretch signal chart, dark nav screen, skeletons | ✅ | #2–#11, #52, #68 |
| On-screen content cleanup + first-run cleanup (no demo trip/data for new users) | ✅ | #26, #38 |
| Supabase backend: accounts, profiles, saved places, trips, recent searches, emergency contacts, community reports + votes, help points, live-share tables, `delete_my_account()`; RLS everywhere | ✅ | #12, #14–#17 |
| Sign-in (email + Google), "Not now", account needed only for posting reports / saving trips / name | ✅ | #14–#17 |
| Email confirmation via Brevo SMTP, resend with cooldown | ✅ live | #60 |
| Offline-first: contacts on phone, outbox, trips cache; lossless outbox (parks rejected changes) | ✅ | #18, #53 |
| Contacts deleted elsewhere stay deleted (tombstones); contact phone validated like the DB regex; contact save crash fixed | ✅ | #33, #57, #62 |
| Any-country networks (MCC-MNC), network family from data, network picker from SIM, 242 countries, ranking by OpenCellID tower counts | ✅ | #19, #34, #39, #40, #43 |
| Search (Geoapify primary, ORS Pelias backup), nearest-first ranking, distances from real GPS, "sri sailam" joined-word retry | ✅ | #20, #29, #35, #70 |
| Real road routes (ORS at api.heigit.org), routes start from GPS, honest route errors | ✅ | #20, #29, #37, #41 |
| Location permission sheet (explain first, then system prompt; Settings fallback) | ✅ | #37 |
| SOS: separate Call 112 + Text location; GPS + maps link + "near X" landmark; honest no-GPS states; never claims delivery | ✅ | #22, #28 |
| OSM help points + landmarks import script; `describe_location`, nearest help by road | ✅ | #22, #23 |
| Offline trip pack RPC; offline map download along route (PMTiles) | ✅ | #25, #27, #30, #36 |
| MapLibre map + OpenFreeMap tiles + own style; tap a place / long-press to drop pin; Directions/Start/Share/Save on place sheet | ✅ | #47, #51, #71 |
| Saved trips/places keep their own data (route snapshot); cleaner trip cards | ✅ | #65 |
| Speed: search/route caching on device, no fake loading, Server-Timing + `tool/measure_speed.mjs` | ✅ | #69 |
| Push notification groundwork (device tokens, FCM v1 function, report alerts trust only DB) | ✅ server side only (no Firebase project) | #24, #58 |
| Shared DB rate limits (`take_api_calls`) | ✅ | #59 |
| Signal coverage v1 (towers + reports + phone readings, geohash squares) | ✅ merged but **OFF** (`SIGNAL_SOURCE=coverage`) | #31, #32 |
| Non-blocking startup, Sentry (off without DSN), bundled DM Sans | ✅ | #54, #55, #56 |
| CI, Supabase auto-deploy, keep-alive ping, release signing + Android release workflow, Android toolchain bump | ✅ | #21, #46, #49, #50, #61, #63, #64, #73 |
| Supabase moved Tokyo → Mumbai | ✅ deployed 2026-12-05 | #72 |

## 2. Open PRs and branches

- **PR #66 – Help tour with real app recordings** (`claude/help-footage`). Open, **has merge
  conflicts** with main. Rehaan said (2026-12-03) **don't merge**; he may record the tour videos
  himself and push them to `assets/tour/{signal,drop,sos,community}.mp4` (+ `.jpg` poster). The
  current clips were recorded on the old stand-in map and need re-recording for the MapLibre map
  (tooling: `tool/tour_clips/` on that branch; build flags `TOUR_RECORDING=true`, `FDSF=2`).
  Wait for Rehaan before touching it.
- **No other open PRs.** Every other `claude/*` branch on GitHub is already merged into `main`
  (checked 2026-12-14; only `claude/help-footage` has commits main lacks). They're safe to delete,
  but deleting is Rehaan's call. `claude-redesign` and `claude/backend-impl` are old, fully merged.
- PR #67 (extra polish) was **rejected and closed**: don't revive it.

## 3. Known bugs / gaps (by severity)

1. **Navigation never follows GPS in release builds.** `navProgress` only advances via the debug
   "Simulate drive" timer (`lib/features/navigation/navigation_screen.dart`); location is one-shot
   (at launch/resume), there's no position stream. Proposed (pending Rehaan): hide turn-by-turn for
   the first beta and add "Open in Google Maps", or build real GPS tracking + route progress.
2. **Community report privacy:** reports are posted at your position **+0.01° lat/lng (~1.5 km off)**
   (`lib/features/community/community_screen.dart` ~line 446), or at the old demo spot if there's no
   GPS fix. Anonymous users can read `reports.user_id` + exact coordinates (no column revoke), and the
   realtime publication broadcasts full rows. Fix needs the community-reports redesign decisions (§5).
3. **Cross-account contact leak:** when someone signs in, phone-only contacts on that phone get
   uploaded into that account (`lib/backend/sync.dart` `_hydrateOnce`). On a shared phone, A's contacts
   end up in B's account. Needs Rehaan's product decision (recommended: no auto-upload; prompt; or a
   "shared on this phone" group).
4. **Reports have no client timestamp / client id:** offline reports get stamped at sync time, and
   retries can duplicate.
5. **Signal is mock data.** `MockSignalProvider` uses the bundled demo catalog; fallbacks like
   `live_routes.dart` `?? 'moderate'` show a made-up level. No `unknown` level exists yet. Several
   widgets bypass the seam by calling `Segment.levelFor()` directly (`navigation_screen.dart`,
   `assistant_screen.dart`, `map_sheets.dart`, `route_details.dart`). **Rehaan: keep the fake data
   until TRAI data arrives** (don't fix yet; it's the planned "signal honesty" PR).
6. Coverage v1 engine only prefetches demo catalog routes and falls back to mock; no app code uploads
   phone samples.
7. Per-IP rate limits (route 20/min) can break a demo where everyone is on one Wi-Fi.
8. No privacy policy / public account-deletion page; Android `allowBackup` is default (on).
9. "Add stops" on the Drive sheet isn't wired (proposal: hide it).
10. Push notifications do nothing until a Firebase project exists (`push-report-alert` not deployed
    with Firebase secrets).
11. ORS free quota (40 req/min shared by all users, 2000 directions/day) is fine for demo/testing but
    too small for a public launch; routes >100 km cost 2 calls. A routing decision is needed before launch.
12. ORS durations have no traffic, so city ETAs are optimistic. **Leave as is** (no region-tuned
    multipliers; Rehaan doesn't want traffic features).
13. Not verified on a real phone yet: offline trip maps in airplane mode (MapLibre + saved PMTiles),
    SIM reading on a real Android device, dark theme contrast / reduced motion at device level.
14. Docs drift: `PROGRESS.md` (stale since 12-01) and `design-system/signalsafe/MASTER.md` (teal /
    Roboto / OSM) are out of date. `pubspec.lock` on main was noted as stale earlier.

## 4. Things only Rehaan can do (laptop / dashboards)

- Pause the old **Tokyo** Supabase project (`qklgdscmtmfbgcfstyha`) once Mumbai is stable (needed
  anyway if a second free project is ever wanted).
- Phone-test on Mumbai: sign-up, Google sign-in, search, routes, SOS.
- Re-run `tool/import_osm_pois.py` against Mumbai if help points are empty there.
- Supabase Auth Site URL: set to `signalsafe://login-callback` so dashboard invites don't open a dead
  `localhost:3000` page (suggested earlier; not confirmed done).
- Any `supabase secrets set` for new keys.
- **TRAI email** (see §6): follow up ~2 weeks after sending if no reply.
- Decide on deleting merged branches (a script was prepared in the project files:
  `branch-cleanup/delete-merged-branches.sh`).

## 5. Decisions waiting on Rehaan (don't build these until answered)

1. **Navigation for the demo:** hide turn-by-turn + "Open in Google Maps" (recommended) vs build
   real GPS navigation.
2. **Drive logger data location** (decision card sent 2026-12-06, unanswered): same Mumbai Supabase
   project (recommended; demo uses <10% of free 500 MB) vs a separate free project (needs Tokyo
   paused) vs CSV files only. Also open: which SIM networks (want a BSNL), phone brands (one
   Xiaomi/Oppo-class), drive date.
3. **Community reports redesign** – 8 questions sent 2026-12-06, unanswered:
   (1) who reports are for (on-road now vs planning tomorrow → lifetime); (2) should a Jio user see
   Airtel reports (never / greyed / toggle); (3) phone-measured vs user-tapped level, whose wins;
   (4) allow reporting a spot passed 20 min ago, and how to stop fake locations; (5) free text vs
   tags only vs nothing; (6) who moderates flagged posts and how fast; (7) reports vs logger vs TRAI
   when they disagree; (8) OK to delete existing test reports with exact locations.
   Proposed direction: auto-fill level/network/tech from SIM + signal, real GPS snapped to a ~300 m
   road stretch, anonymous display ("a Jio user, 2 h ago"), tags not free text, faint until
   corroborated, query = route corridor + same network + recent, team reviews only flagged posts.
4. **Contacts on shared phones** (bug 3 above).
5. **Routing provider before public launch** (ORS free limits). Options researched: TomTom (no card,
   20K routing/month with traffic), Ola Maps (100K/month free but may need a card). Ask with options.
6. Money for team drives (bus/car costs) is Rehaan's call.

## 6. Signal data plan (the big remaining piece)

How signal is calculated was put on hold until the team decided. Current thinking (2026-12-05/06):

- **OpenCellID is useless for India 4G/5G** (no recent LTE/NR cells for MCC 404/405 in the data
  counted; Jio has none). So India v1 is **measurement-first**, "unknown" by default.
- **TRAI Network Anubhav** (anubhav.trai.gov.in, launched Nov 2026) has per-operator independent
  drive-test (IDT) trails with RSRP buckets along highways (e.g. continuous Jio 4G samples on NH44
  near Kurnool). No API; licence: TRAI's copyright policy allows free reuse **only after permission
  by email** and with prominent attribution. Plan: Rehaan emails TRAI from his college mail (CC the
  guide) asking reuse permission + raw IDT CSV. **Don't scrape or ingest without permission.** Don't
  block on the reply. A TRAI NH44 report (Apr 2026, 473.7 km) shows "poor" = RSRP < −110 dBm and the
  highway problem is mostly weak *data* on BSNL/Vi + ghat sections, rarely zero service.
- **Own drive logger** (design doc written 2026-12-06, **awaiting approval, no code yet**):
  Kotlin foreground service (type location) recording every 25 m or 5 s + on service-state change,
  both SIMs, GNSS time + elapsedRealtime + boot count; a tiny data-check ping every 30 s to a file in
  our own Supabase Storage; SQLite outbox on the phone (50 MB cap); batched upload via RPC
  `ingest_drive_batch` (≤2,000 rows, PK `(trip_id, sim_slot, seq)`, on conflict do nothing,
  server-issued trip ids); server tables `drive_trips`, `drive_readings` (daily partitions, 14-day
  retention), `cell_observations` (trip × geohash-7 × network), `coverage_squares` (public, rebuilt
  nightly via Supabase Cron). Trim first/last 500 m of each trip for privacy. Show "measured" only
  with ≥2 trips on ≥2 days. Separate SERVICE (call/SMS) from DATA per stretch.
  Build order: server tables → Kotlin logger + hidden team screen → uploader → Hyderabad test drive →
  `MeasuredSignalProvider` + `coverage_along_route` + `unknown` level → Hyderabad–Srisailam drive.
- Demo story: "Here's the Hyderabad → Srisailam route; the app warns about these dead stretches before
  you leave; we measured them, and TRAI's own drive tests agree."

## 7. Suggested next work, in priority order

Each item = its own branch + PR; items marked 🛑 need Rehaan's answer first.

1. 🛑 **Navigation decision** (§5.1), then either hide nav + Google Maps deep link (small PR) or GPS
   tracking + route progress.
2. 🛑 **Report privacy hotfix** (bug 2): real GPS only (require a fix), snap/coarsen location, revoke
   anon select of `user_id`/exact coords, stop broadcasting full rows over realtime. Can be done ahead
   of the full redesign once Rehaan says go; deleting old test reports needs his explicit yes.
3. 🛑 **Shared-phone contact fix** (bug 3).
4. **Reports v2** (after §5.3 answers): client uuid + observed-at (GPS time > elapsedRealtime + boot
   id > wall clock), auto-filled level/network/tech, corridor query.
5. **Privacy policy page + account-deletion page + Android backup rules** (needed for Play Store).
6. 🛑 **Drive logger** (after §5.2): build in the order in §6.
7. **Signal honesty** (`unknown` level, route the `levelFor()` callers through `SignalProvider`):
   **only when Rehaan says** (he wants fake data kept until TRAI/logger data exists).
8. Re-record or replace help tour clips (PR #66, wait for Rehaan).
9. Refresh `PROGRESS.md` and `MASTER.md` so they match the app.
10. Later: live trip sharing UI + dead-zone watchdog (needs decisions on viewer link and who gets
    alerted), push via Firebase, iOS project (carrier from region settings), routing provider for launch.

## 8. Where the extra material lives

- Project shared files (Claude project, not in the repo): `architecture-uml/` (11 diagrams),
  `audit/` (screenshots from the 2026-11-30 audit), `gmaps-reference/GMAPS-UI-BREAKDOWN.md` (frame-by-
  frame Google Maps reference + animation timings), and before/after screenshot folders per PR.
- Claude Docs/Artifacts written for Rehaan (only Rehaan's claude.ai account can open them; the key
  content is summarised in this file): production audit (2026-11-30), code audit (2026-12-02, NO-GO
  4.2/10, Phase 1 blockers since fixed), second review + signal plan (2026-12-05), drive logger
  design (2026-12-06), backend plan (2026-11-27).
- In repo: `supabase/README.md` (backend setup), `docs/offline-maps.md`, `docs/signal-coverage.md`,
  `docs/release-signing.md`.

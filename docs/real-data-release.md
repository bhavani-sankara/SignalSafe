# Real-data release plan

## Nationwide road coverage

On this Windows workstation, start the monitor with
`powershell.exe -File tool/start_dashboard.ps1` from the repo root.
Open http://127.0.0.1:8765/ for nationwide collection. Keep the PC awake
and restart the dashboard after reboot. Local collection ignores test routes.
The dashboard samples every ten seconds and uses up to thirty minutes of
history. The map estimate follows the slowest unfinished operator. The
drive-test estimate excludes future discoveries. Empty checks and unavailable
files do not establish signal coverage. Training remains a separate step.

Cloud collection follows the nationwide zoom and refresh schedule. Migration
`20261219000100_national_collection.sql` retires the route cron job and
restores ordinary priority. Older apps receive a successful acknowledgment
without storing or scheduling the request. Retired records are historical.
Saved routes can be replayed offline and never contribute extra release points.
The existing signed evidence publisher uses the configured local job credentials.

1. The TRAI worker reserves a fifth of requests for the land survey. It seeds
   all operator/year combinations even where coarser tiles returned no points.
   The dashboard counts completed checks, including empty results. The grid
   download uses zoom 10 XYZ coordinates. Drive cells, user readings and
   predicted points have separate counts in Airtel, BSNL, Jio, Vi order.
   Tower sites are geographic context only. Elevation is checked at tile centres.
2. The road index reads the cached Geofabrik India extract named by
   `assets/map/india-towers.json` from the local SignalSafe India cache.
   It needs osmium, Shapely 2 and the existing scientific Python environment.
   A changed extract triggers reindexing. Road cells are about 125 m across.
   The estimator checks cells near drive tests and requires bracketing anchors,
   consistent terrain, held-out accuracy by band and no nearby weak conflict
   for a positive estimate. Most roads can remain unestimated.
3. The evidence worker packages approved points by location in the existing
   EVD1 format. The app prefers measurements. The number of generated points
   includes overlap and cannot be converted to kilometres. The cloud publisher
   and offline replay run separately. A successful replay refreshes the data
   in an existing build/route_preview directory. Reload and search again to use
   new assets. An existing offline APK retains its bundled data.
4. The monitor checks every five minutes. It replays the longest qualifying
   continuous OSM way per one-degree start cell and road class through Flutter
   when the inputs change. This selects roads without consulting measurements.
   These routes can overlap training geography. Replay measures availability,
   while separate hidden cells test prediction error. The sample favours long
   ways and does not estimate national road coverage. Results list metres in
   measured, estimated, operator-only, unknown order. A change during replay
   invalidates the run. See data/india/nationwide/flutter.log for failures.

The monitor requires Flutter on PATH and the existing survey databases.
Place a stop file in data/india/nationwide to pause this monitor independently
of the downloaders. Road data © OpenStreetMap contributors, ODbL.

### User-test areas

TRAI user tests describe resolution 10 H3 cells. The EVD1 encoder appends
two optional nine-byte records after a matching cell centre. Flags 254 and
255 identify the first and last three vertices. Each record stores three
signed latitude/longitude byte pairs in hundred-thousandths of a degree
relative to the rounded centre, followed by two padding bytes and the flag.
Legacy readers skip these layers. New readers keep a one-unit inset from each
edge to avoid crossing a rounded cell boundary. Old packages and nonhexagonal
cells retain the 45 m fallback. These are cell summaries, not GPS readings
from every metre of a road. The geometry change does not change prediction
thresholds. The replay reads the bundled assets by default. For an isolated
comparison set SIGNALSAFE_HEX_TRIAL=1 for the Flutter test process only and
place the candidate package in build/hex-test.bin.

The goal is a useful route search and drive with the same interactions as
the demo. The app must never invent reception to complete a chart.

1. Check the offline build. Run python tool/apk_replay.py against the test
   APK. Compare measured, estimated, operator-only and unknown kilometres
   for every registered route and network, with no cloud cache. Use the
   report in build/apk-replay/verified.json only for the matching APK hash.
2. Check the phone experience. Search and swap operators, scrub the
   chart, inspect weak stretches, start navigation, reroute, save and
   reopen offline. Check that the map, inspector and alerts agree at each
   position. Repeat with no data, a short weak stretch and a long gap.
3. Close delivery gaps first. Compare the packaged route replay against
   the latest local data and a signed online refresh. Count a download as
   progress for users only once a phone can load it. Prioritise missing
   corridors and new independent drive measurements.
4. Validate the remaining gaps. Keep weak-signal misses and false alarms
   visible for each network and gap length. Use independent opt-in trips
   for field checks when available. Retain operator-only or unknown labels
   wherever the strength evidence is insufficient.
5. Repeat on new registered routes and before shipping. Track route
   kilometres and actual warning quality, including regressions after
   synchronisation. Keep research estimates separate from releases.

## Gap trials and spoken alerts

The dashboard compares the existing radio model and a second estimate on
the same held-out observations. It weights nearby training residuals using
site distance, terrain, woodland, road shape and the operator mask. Only
calibration rows select blend, bias and warning threshold. A worsening
P90, average error, weak miss count or alarm count vetoes the trial.
The app never reads this experimental output.

The evidence worker separately tests three consistent drive-test anchors,
including one beyond 500 m and within 1 km. This extension can only fill
points where the original interpolation produced no value. Every network
and signal band has to pass its own held-out checks. Dashboard candidate
counts are before overlap with measurements.

Live voice guidance checks the selected operator on each valid on-route
GPS update. With voice and blackspot notifications enabled, a cue can
precede a continuous weak stretch of at least 100 m. The lookahead is
about one minute of driving, bounded between 300 m and 2 km. Turn prompts
take priority. Speech skips stationary or inaccurate fixes, uses a two-minute
cooldown and remembers each section end. The all-network setting requires
weak evidence on all four networks. The visual indicator also shows shorter
weak stretches. Field verification requires a physical Android device.

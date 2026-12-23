# Signal coverage v1 (a candidate, not a decision)

How SignalSafe works out signal is still open: rules, towers + terrain, crowdsourcing, or a mix.
This is **one working candidate**, so the team can compare it with real data instead of on paper.
It lives in its own migration and its own app provider. Dropping it changes nothing else.

## The idea

The map is cut into squares about 1.2 km × 0.6 km (geohash, 6 characters). Each square and
network family (Jio, Airtel, Vi, BSNL, or any MCC-MNC code abroad) gets a **score** from 0 (no signal) to
1 (strong) and a **confidence** from 0 to 1. Three sources feed it:

| Source | Where from | Weight |
| --- | --- | --- |
| Towers | OpenCellID export (`tool/import_opencellid.py`) | 1 (a guess: close to a tower = probably signal) |
| Reports | People's reports in the app, last 30 days, within 1 km | 0.6 each, up to 5 |
| Readings | Signal strength phones send in (opt-in), last 60 days | 0.5 each, up to 20 |

So a dozen real readings outweigh a tower guess. That matters in hills and forests, where towers
"cover" places that are really dead zones. Squares with no data come back as **unknown**, never
as "no signal".

Score → level: ≥ 0.75 good, ≥ 0.5 moderate, ≥ 0.25 weak, below that none.

## Database (`supabase/migrations/*_signal_coverage.sql`)

- `towers` is readable by everyone. Only the import (service key) writes it.
- `signal_samples`: signed-in phones can **insert only**. Nobody can read readings back, not even the
  sender. The app rounds positions to ~100 m before sending. Limit: 600 an hour per person.
- `coverage_cells` holds the blended result and is readable by everyone.
- `rebuild_coverage(west, south, east, north)` rebuilds a box of up to 4 square degrees. Only the
  service key can run it (the import does, with `--rebuild`).
- `coverage_along(route)` takes `[[lat, lng], …]` and returns a level and confidence per point and family.
- `network_family(code)` maps Indian MCC-MNC codes to jio/airtel/vi/bsnl (a starter list).

## Try it

```sh
python3 tool/import_opencellid.py 404.csv.gz 405.csv.gz --bbox 77,15,81,19 --dry-run
export SUPABASE_URL=https://kpuzcbwuhvngebbixgbc.supabase.co
export SUPABASE_SECRET_KEY=...   # your terminal only, never the app or the repo
python3 tool/import_opencellid.py 404.csv.gz 405.csv.gz --bbox 77,15,81,19 --rebuild
```

The app uses it only when built with `--dart-define=SIGNAL_SOURCE=coverage`.

## Known limits

- Tower ranges in OpenCellID are rough, and many Indian rows are old (2016 GSM).
- There's no terrain yet. SRTM elevation for line-of-sight is the obvious next step if the team keeps this.
- iPhones can't read signal strength, so readings come from Android only.

## Historical TRAI IDT snapshots for local testing

The [Network Anubhav IDT dashboard](https://anubhav.trai.gov.in/citizen/my-speed/dashboard?dataSource=idt)
serves sampled vector tiles. To reproduce the two independent extracts in a Python environment, run

```sh
python -m pip install requests mapbox-vector-tile
python tool/export_trai_idt.py hyderabad
python tool/export_trai_idt.py corridor
```

Each preset writes two files under the Git-ignored data/trai directory. Tiles are cached under
build/trai/z12 (Hyderabad) or build/trai/z10 (wider Hyderabad–Srisailam area). Use a fresh cache
for an updated snapshot. The presets overlap and must be evaluated separately.

- The idt_points CSV keeps the map coordinates, timestamp as supplied (timezone unspecified),
  radio metrics, source labels and tile path relative to https://tiles.trai.gov.in/idt/data/.
  The BSNL & MTNL layer maps to bsnl. Some city labels disagree with the geometry.
  Tile coordinates are quantized, with grid spacing around 2.4 m at zoom 12 and 9.6 m at zoom 10.
  These figures describe the grid, not GPS accuracy. The map omits some measurements at both zooms.
- The coverage_cells CSV fits an empty test copy of public.coverage_cells. Import with the CSV
  header and let updated_at default to the import time. Each row combines 4G and 5G for one
  geohash and family using the readings-only score and confidence formula. Confidence reflects
  sample count only. This historical experiment deliberately includes dates beyond the live
  60-day window. Keep it out of production and signal_samples. Running rebuild_coverage can
  replace these scores. Missing rows mean unknown coverage.

On 17 December 2026 the corridor extract had no points south of 17.1757 N.
The files are for local evaluation. Check redistribution rights before publishing.

## Nationwide IDT collector (Windows)

Run from the repository root. The Python packages are isolated in the ignored build directory.

```powershell
python -m pip install --target build/trai/deps requests mapbox-vector-tile pyarrow
./tool/start_trai_india.ps1
python tool/trai_india.py status
python tool/trai_india.py pause
```

Run the launcher again to resume after a pause, shutdown or interruption. Wait for the worker to
exit before resuming. A Windows file lock prevents concurrent workers. The hidden worker runs
during the signed-in session and cannot transfer during sleep. It does not start on boot.
A Flutter clean can remove build/trai/deps. Reinstall the dependencies if needed.
Logs, the SQLite queue and Parquet parts live together under data/trai/india. Keep them together
and avoid syncing a running SQLite database between machines. The queue grows as tiles are
discovered. Its current size cannot predict the remaining time.

The [TRAI IDT catalogue](https://tiles.trai.gov.in/idt/data.json) lists operator-specific
annual coverage layers for 2025 and 2026. Each uses zoom 15. IDs 1, 2, 4 and 5 correspond to
Airtel, Vi, BSNL/MTNL and Jio. Combined all-operator tiles lack the operator field.
The job covers 68–98 E and 6–38 N, a geographic window that includes India and some surrounding
territory. This excludes large coordinate outliers. A separate zoom 7 grid explores the region.
Populated tiles trigger checks of all four children. Zoom 11 and higher also guide early leaf
downloads. A sampled or empty parent can hide an isolated track. This is a best-effort map
extract. No record means unknown. The queue records empty and failed requests separately.

One worker waits one second after each successful response. It backs off after errors, honors
Retry-After, stops on HTTP 401/403, six consecutive errors or less than 5 GiB free, and marks a
tile failed after four unsuccessful attempts. Check timestamped .err and .log files and status
before using ./tool/start_trai_india.ps1 -RetryFailed after resolving errors. No automatic restart.
Only zoom 15 points enter the output. SQLite commits tile completion and pending records together.
Published Parquet parts use Zstandard compression. Buffered points appear in status before
publication. A restart publishes pending batches first. Tile borders are half-open and identical
observations within one tile are collapsed. Distinct source years may contain overlapping tests.

Each row retains the raw date, radio label, coordinates, geohash, family and metric strings.
Use rxlev for 2G, rscp for 3G, rsrp for LTE and ssRsrp for 5G. Empty strings mean missing data.
To rebuild a local historical coverage_cells CSV from published parts while the job runs, use

```powershell
$env:PYTHONPATH = 'build/trai/deps'
python tool/trai_india.py snapshot
```

The CSV is a point-in-time export. It averages valid per-radio scores for each point before
grouping by cell and family. Confidence uses point count only. This ignores age and clustering,
so use the CSV for historical testing only. No production writes or redistribution are included.

## India cell and elevation reference data

The historical 404 and 405 CSVs from the earlier India network coverage dataset can be
prepared and checked without uploading anything. Use a source folder with both original CSVs.

```powershell
python tool/india_cells.py "path/to/source"
python tool/import_opencellid.py data/india/cells/404.csv.gz data/india/cells/405.csv.gz --dry-run
```

The resulting inventory.json reports update dates, radio counts and rejected rows. These
are estimated cell positions with many cells potentially sharing a mast. The newest records
in this snapshot are from April 2023. Keep these out of live predictions until calibrated.
The separate assets/map/india-towers.json index comes from the 15 December 2026 Geofabrik
India extract (© OpenStreetMap contributors, ODbL). Communication towers can serve other uses.

The elevation worker downloads the [Copernicus GLO-30 public surface model](https://copernicus-dem-30m.s3.amazonaws.com/readme.html)
as GeoTIFFs to %LOCALAPPDATA%/SignalSafe/india/elevation, outside the synced repository.
Buildings and vegetation may contribute to the height. The 68–98 E, 6–38 N window includes
neighbouring land. One worker checks the download length, single-part ETags when available,
raster metadata and a sample before publishing a completed tile. It keeps a 10 GiB free-space
reserve. Rerun the launcher after a pause, shutdown or error. Completed tiles are skipped.
The current machine needs requests and rasterio in its regular Python environment.

```powershell
./tool/start_india_elevation.ps1
python tool/india_elevation.py status
python tool/india_elevation.py pause
```

To isolate explicitly mobile-tagged sites from the bundled communication index, run
`python -m pip install --target build/india-deps osmium` then
`./tool/start_india_mobile_sites.ps1`. The worker obtains the matching dated
[Geofabrik India extract](https://download.geofabrik.de/asia/india.html), verifies its MD5
and keeps the source in %LOCALAPPDATA%/SignalSafe/india. See mobile.log and mobile.err
there. After completion, data/india/cells/osm-mobile.json contains only matched nodes and
ways tagged communication:mobile_phone=yes. It is a subset of the bundled sites.

## Hyderabad to Srisailam offline pilot

The driving route uses the project's Hyderabad and Srisailam example coordinates.
Geometry is from OSRM with © OpenStreetMap contributors, ODbL. The first route response
is cached in data/india/model/route.json. Registration is for offline evaluation only.
The local and cloud schedulers ignore route selections. National publication
does not use study-specific predictions.

The model uses NumPy, pandas, SciPy, scikit-learn, joblib, rasterio and pyarrow.
After downloading more TRAI parts, rebuild and check the local snapshot in PowerShell.

```powershell
$env:PYTHONPATH = 'build/trai/deps'
python tool/train_route_pilot.py
python tool/check_route_pilot.py
```

Inputs include the two local IDT snapshot CSVs, published India Parquet parts,
historical LTE estimates, and elevation rasters. Use only trusted local joblib files.
The model uses the highest available zoom per roughly 250 m grid bin and family/technology
and gives each bin one median target. Mixed radio rows can contribute to both targets.
4G uses RSRP, 5G uses SS-RSRP. The LTE location features are historical infrastructure
proxies, including for 5G. The OSM enrichment job is independent of this training run.

Outputs under data/india/model include training_bins.csv, pilot.joblib, validation.csv
and route_predictions.csv. Each route row represents a 250 m sample or the final endpoint.
Blank estimated_dbm means unknown. The 1 km cutoff to the nearest same-family and
same-technology measurement bin is a pilot assumption. Supported kilometres count intervals
with both endpoints inside that cutoff. This does not measure connectivity or availability.

Validation groups 2 km blocks into five folds with a 250 m exclusion buffer. MAE in dB is
computed on held-out bins within 1 km of retained training data. The candidate columns are
training median, inverse distance weighting over six neighbours, Extra Trees using elevation,
local relief and LTE proximity/density, and the equal-weight blend of the last two.
These folds also select the method, so errors are model-selection estimates. An independent
rural test and current measurements are needed before using this for travel advice.

### Automatic refresh on Windows

The TRAI launcher also starts the local route watcher when the pilot route is cached.
Only one watcher can hold the Windows lock. It checks immediately and every five minutes
after each pass. A sleeping or signed-out PC cannot run checks. After a reboot, restarting
the TRAI launcher also restarts the watcher. There is no login task or cloud deployment.

```powershell
./tool/start_route_pilot.ps1
python tool/watch_route_pilot.py status
python tool/watch_route_pilot.py stop
```

Only completed Parquet parts inside the pilot training window can trigger retraining.
Buffered queue rows are included after the collector publishes them. The watcher compares
file signatures, then the actual training bins. Empty tiles, unrelated parts and unchanged
bins are skipped. For a forced run after changing code, elevation or historical cell data,
run the training command above. It signals the active watcher if one is already running.

Candidates train separately. Before promotion they must preserve existing operator layers,
pass spatial validation with finite scores and at least 30 supported holdout bins per layer,
match or beat the fold median baseline, and reproduce every route sample from the saved model.
The selected MAE can rise when the evaluation geography changes. These are pilot checks,
not an independent accuracy guarantee. Failures are logged and retried on the next poll.

Use data/india/model/refresh/current.json to locate a complete version directory for
multi-file reads. The original filenames remain available as mirrors. The initial set and
one prior validated version are retained. The refresh directory also contains history.jsonl
with UTC timestamps and metrics, status.json for the latest check, and per-process logs.

### Local route monitor

Run `./tool/start_dashboard.ps1` from the repo root and open
[SignalSafe route monitor](http://127.0.0.1:8765/). The local server needs Python,
requests, numpy and psutil. It binds only to 127.0.0.1 and exposes the monitor,
status, local place search and route registration. The dashboard refreshes every 10 seconds while open. A running worker
means its process is present. It may be waiting on network I/O. The TRAI percentage
counts checked route jobs, including empty responses. The nationwide queue grows.
Model-supported kilometres come from the last validated version. Hover or tap the
elevation chart, or use the arrow keys, to inspect each 250 m route sample.

### Tracking additional areas

Choose **+ Add route** in the dashboard. Search by name or enter latitude, longitude,
then select a suggestion for each endpoint. Check the district and coordinates before
selecting **Add & start**. For a new route the public OSRM service receives the two
coordinates. Registration activates the route and starts the same local pipeline as the CLI.
Existing routes reopen without queueing duplicate work. Paused collectors stay paused.

Search uses a local index of the [GeoNames India extract](https://download.geonames.org/export/dump/)
under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), filtered and normalized for
name lookup. The launcher builds the ignored data/india/places.sqlite file if missing.
Coordinates remain usable without the index.

The monitor defaults to **Follow active work**. The active ID comes from
data/india/active-study.json. Choosing a particular route or All India pins only the
current browser tab. Switching views never queues downloads or changes training.

For a new route, save its OSRM response with full GeoJSON line geometry as
`data/india/studies/<slug>/route.json`. Use a new slug for a changed route.
Run `python tool/route_pilot.py --id <slug> --endpoints "Origin" "Destination"`
to register a local diagnostic case. Registration never changes national
download order, training triggers or evidence publication.

### Legacy regional diagnostics

These tools can be run separately with cached data. The nationwide dashboard
does not launch them. The following describes the offline research workflow.

1. Builds regional.json for a 5 km training corridor using existing observations.
   Elevation collection follows the national inventory.
2. Reuses the two historical LTE exports in data/india/cells and maps local cell codes
   via tool/regions/india_radio_codes.json from the accompanying MCC-MNC India table.
   Ambiguous legacy mappings are omitted. DOLPHIN maps to the BSNL/MTNL family.
   If a layer has no LTE sites, training can still use terrain and nearby measurements.
3. Starts a per-route watcher and any missing national collectors, respecting pause
   flags. Keep the computer awake. Launching the TRAI worker after reboot also starts
   configured route watchers. Resume the elevation and dashboard launchers separately
   if needed. Each watcher has its own lock, status and model directory.
4. Waits for regional elevation tiles and sufficient supported data. Missing tiles,
   sparse observations or limited 5G drive tests can delay a model indefinitely.
   Waiting routes poll every minute. Validated routes check every five minutes.
   The existing Hyderabad pilot retains its original study window for continuity.
5. Runs spatial validation on eligible 4G and 5G layers, checks saved predictions,
   preserves previously published layers and updates the dashboard automatically.
   Collection counts can include other radio technologies. A validated snapshot is
   an offline experiment and never updates Supabase or the phone app.

Run `python tool/check_regional.py` with the pilot Python dependencies on PYTHONPATH
to replay cached observations in an isolated temporary study. This requires the
local Hyderabad pilot data and its elevation tiles.

### UDT and experimental terrain profiles

Run from the project root with the pilot dependencies installed. Use a separate
terminal for the collector. Running the same collector again after it exits
resumes unfinished tiles and includes newly registered routes.

```powershell
$env:PYTHONPATH='build/trai/deps;tool'
python -m pip install h3==4.5.1 --target build/trai/deps
python tool/trai_udt.py
```

The public [User Data Tests map](https://anubhav.trai.gov.in/citizen/my-speed/dashboard)
serves polygons at multiple resolutions in one tile. Only zoom 15 H3 resolution
10 cells are retained in data/india/udt/coverage.sqlite. The cells table stores
center coordinates, c_* counts, sig_* and sig_*_p50 by operator, H3 and technology.
Centers are approximate locations. NR subtypes overlap 5G. Avoid summing them.
The tiles table records UTC fetch times. The feed has no year in its URL.
Repeated runs reuse the first observation per key and do not refresh old data.
An empty tile or missing cell gives no evidence of service quality.

```powershell
$env:PYTHONPATH='build/trai/deps;tool'
$env:SIGNALSAFE_STUDY='hyderabad-srisailam'
python tool/terrain_engine.py
$env:SIGNALSAFE_STUDY='bengaluru-mysuru'
python tool/terrain_engine.py
python tool/check_terrain.py
```

These are manual offline runs using trusted local pilot snapshots. Outputs live
under each study's terrain_v2/<pilot version>. The model samples 101 positions
on a straight path to the nearest historical LTE proxy at 60 m to 5 km,
assuming 1.5 m and 30 m above the Copernicus surface. Zero profile fields with
has_profile=0 indicate missing geometry. The proxy can differ from the serving
site, especially on 5G. This is a learned feature, not a radio propagation survey.
The candidate blends trees and distance interpolation equally. Compare validation
MAE in dB against pilot_blend and the selected pilot_mae on identical folds.
Scores are development estimates within 1 km support. The overlap audit counts
nearby UDT centers across operators separately, without feeding them into training
or extending model support. Rerun the audit after collection for updated counts.

### Automatic IDT + UDT experiment

On Windows, starting the local dashboard launches one locked watch_fusion.py
worker. It checks registered routes 90 seconds after each pass, resumes the
UDT queue when idle and respects data/india/udt/pause for new collector starts.
An existing download finishes its current queue before new routes enter it.
Create data/india/udt/stop to stop scheduling after the pass. Remove it and
restart the dashboard or run python tool/watch_fusion.py to resume. The worker
also skips routes with refresh/stop or fusion_v2/stop. A running collector
is independent of the scheduler. These processes require the PC to be awake.

After a new IDT snapshot or more UDT tiles, fusion_v2.py uses the latest validated
IDT layers and 4G/5G UDT p50 centers within 1 km of route samples. It keeps the
IDT target in occupied 250 m bins, otherwise taking the median of hexagon medians.
The signature skips unchanged inputs. New runs write to fusion_v2/run-* with
a current.json pointer switched only after successful completion. The model
and dashboard comparison are experimental. The existing pilot remains live.

Validation uses 2 km blocks with a 250 m exclusion on both sources. Compare
the pilot and candidate on identical IDT holdouts with IDT support. New coverage
requires at least 30 such tests and no worse mean absolute error, plus 30
supported UDT holdouts outside IDT range across all five folds beating the
training median. These are development thresholds, not field verification.
Demand both endpoints supported on one layer and union intervals across layers.
The gap denominator is the current IDT snapshot, so it can change after IDT
refreshes. Nearby evidence uses a 250 m center radius independently of the
1 km prediction radius. These distances overlap and must not be added together.
Run python tool/check_fusion.py with the pilot dependencies to verify snapshots.

### V3 corridor research

The Windows dashboard starts v3_corridor.py and watch_v3.py in the background.
They discover registered driving routes, including new dashboard additions.
Place a stop file under data/india/v3 to stop these two workers after their
current work. Remove it and restart the dashboard to resume. The existing IDT
and centerline UDT collectors run independently. A study's v3/stop skips it
on subsequent passes. Route geometry is immutable per study ID.

* The side queue uses overlapping conservative squares along 50 m road samples
  to include a 1 km buffer. The rectangular approximation includes some extra
  tiles near bends. It checks additional z15 tiles and z12 parent tiles from
  the public TRAI coverage feed. SQLite commits each response with its checkpoint.
  Fine H3 resolution 10 cells enter the same deduplicated V2 input as before.
  Regional H3 resolutions 8, 7 and 6 are stored separately, with the finest
  available parent per location and layer used for context only. Coarse medians
  may include the evaluation observations, so they never enter the regression.
* watch_v3 checks for changes four minutes after each pass. It matches the latest
  validated V2 inputs, Ookla performance and mobile-site proximity. For a new
  route without validated V2 layers it reports context only. Rechecks of the
  operator landing pages, mobile quarter and cell snapshot are daily. Operator
  links are for visual comparison. HTTP success does not establish data reuse
  rights, coverage at a coordinate or map rendering success.
* The optional OPENCELLID_TOKEN environment variable enables getInArea at the
  next supervisor start. The worker sends route area boxes to OpenCelliD only
  when configured. It samples 0.1 degree boxes along the road with a daily
  budget of 40 pages per route, persisting partial progress. It keeps only
  location, technology and operator family. India coordinates may be rounded
  to two decimals. These estimates never identify the serving mast.
* Each study's v3/current.json points to an offline run with predictions.csv,
  validation.csv and model.joblib. V3 compares against V2 using identical
  training bins, terrain and held-out blocks. It adds log-transformed mobile
  speed, latency and test count from the nearest tile center within 500 m,
  a missingness indicator, proximity to an explicit OSM mobile site and
  optional newer operator locations. Distances to sites are capped at 5 km.
  The V2 gap rule must pass and V3 must also pass against V2. Dashboard
  distances use the union of intervals across layers. Evidence totals overlap.
  Run python tool/check_v3.py with the pilot dependencies to check this.

Local research only. Keep outputs outside production. Source information
and applicable terms are available from the following providers.

* [Speedtest by Ookla](https://registry.opendata.aws/speedtest-global-performance/)
  mobile performance tiles, CC BY-NC-SA 4.0. The pipeline selects regional
  rows and transforms aggregate features. No operator-specific signal labels.
* [OpenCelliD](https://opencellid.org) via the
  [yuiseki snapshot mirror](https://huggingface.co/datasets/yuiseki/opencellid),
  CC BY-SA 4.0. The India subset selects MCC 404 and 405. An empty new snapshot
  leaves previous inputs in place. [Area API](https://docs.opencellid.org/docs/api/cells-in-area).
* [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL,
  via the local Geofabrik India mobile extract.
* [TRAI operator directory](https://www.trai.gov.in/consumer-info/mobile-coverage-map/service-providers).

### V3 operator map pilot

The V3 watcher runs tool/operator_maps.py on a new route and every 30 days.
Partial batches retry after a day. Place a file named operators.stop in the
study's v3 directory to pause imports. Cached comparisons can still run.
Requires Pillow, Shapely 2.1+ with GEOS 3.10+, the pilot dependencies and
the dashboard's GeoNames places.sqlite. Run tool/check_v3.py for local checks.

* BSNL 4G uses the map's state GeoJSON files with CRS84 and a −110 dBm
  threshold. Nearby GeoNames settlements estimate which state files to load.
  This can miss a service area near a border. Rounded coordinates, geometry
  repairs and sampling every 250 m affect distances. The earlier 25 m audit
  used finer intervals. Empty site fields are ignored.
* New imports for Airtel, Jio and Vi intersect the original route polyline with
  every zoom 10 tile it crosses, separately for 4G and 5G. Existing three-tile
  pilot studies retain their label until refreshed. Airtel and Jio
  use the observed overlay colors and alpha. Transparent pixels are outside
  the painted mask. Vi uses TMS rows and a linear grayscale interpretation
  based on the published renderer's black and white color stops. Transparent
  Vi pixels, ambiguous edges and missing tiles stay unknown. Zero means
  outside the classified map mask. It cannot establish an outage.
* The operator comparison uses matching regional IDT bins, including nearby
  roads, thresholded at −110 dBm. Balanced accuracy averages sensitivity and
  specificity when both target classes exist. V3 trials require 30 matches
  and both map classes. A layer is retained only above 50% balanced accuracy
  with a lower five-fold spatial MAE than the same V3 without that input.
  These folds are used for selection, so the results are exploratory. Operator
  masks cannot independently extend support. Vi 5G needs matching IDT bins.
* The study's v3/operators.json lists source URLs and import failures.
  operator_samples.csv contains coordinates, distance and masks with blank
  values for unknowns. Each run's operator_validation.csv contains confusion
  counts, trial results and inclusion decisions. Keep this pilot local.

### National operator overlays

The India queue in data/india/operator_india/land.sqlite uses the
[geoBoundaries gbOpen India footprint](https://www.geoboundaries.org/api/current/gbOpen/IND/ADM0/)
from DataMeet India community and Election Commission of India (CC BY 2.5 IN),
supplemented by GeoNames settlement locations. This is a tile selection aid.
Coastal and border tiles can include locations outside India. The queue
interleaves states before working through the remaining tiles. It reuses the
operator_audit cache, checks available BSNL regions and separates files with
unrecognized thresholds. Missing files do not establish a lack of service.

The dashboard resumes an initialized queue on Windows. To pause, create
data/india/operator_india/pause. Remove it and restart the dashboard to resume.
The first start uses python tool/india_operator_maps.py with the V3 dependencies.
The dashboard starts `python tool/india_evidence.py` once land.sqlite exists.
The worker waits ten minutes between scans and reuses cached observations.
It compares downloaded operator maps with TRAI drive tests by operator,
technology and roughly 250 m grid cell. It gives each day's median equal
weight. This checks operator maps independently of their predictions.
V3 also uses TRAI data, so these comparisons cannot measure V3 holdout accuracy.

Download [map comparisons](http://127.0.0.1:8765/map_matches.csv) or
[weak locations](http://127.0.0.1:8765/weak_signal.csv). A candidate needs
at least three distinct timestamps on a day with median signal below
−110 dBm and no observed daily median at or above that threshold for the
same operator and technology. Repeat dates strengthen the evidence.
The multiple-operator filter looks for same-day weakness across operators
with no stronger observed layer that day. Nearby places are approximate.
Missing observations remain unknown. Weak signal alone cannot establish
loss of service. Sampling and incomplete downloads limit national estimates.

Each updated V3 route has map_intervals.csv with interval endpoints, IDT gap
flags, mapped layers and validated support. The combined raster distance takes
the union of positive intervals across Airtel, Jio and Vi. Hyderabad retains
pilot_operator_samples.csv to compare the same road and current IDT gaps.

## SignalSafe Field

### Historical route coverage

The default configured app shows historical TRAI independent drive tests.
The dashboard checks source batches every ten minutes and refreshes
`assets/history/india.bin` when they change. Run `python tool/export_history.py`
to rebuild the snapshot manually. The offline snapshot contains operator and
radio technology aggregates, with no individual handset trips. This local
copy feeds the research dashboard and APK fallback. Phone publishing runs
independently on Supabase. The PC can be off.

Cron runs `idt_cloud.tick()` every five minutes. The private worker takes
up to 12 tasks, explores four child tiles per nonempty parent, and merges
only zoom 15 IDT samples. Discovery starts with the 2025 and 2026 TRAI
layers for Airtel, BSNL, Jio and Vi. Add newly confirmed year layers to
the zoom 7 seed query when TRAI exposes them. Completed jobs re-enter the
queue after 30 days. First accepted timestamp medians are retained on
repeat visits. Late corrections to already observed timestamps need a
separate rebuild. Every 24 hours, if changed, the worker checks for loss
of existing keys or samples, signs the IDT1 package, publishes and verifies
the download. The local dashboard reads cloud status every ten minutes.

### Regional offline coverage and validation

The nationwide collector also marks changed 2° × 2° regions. A separate
cron checks every three minutes for pending work. Each region updates at
most once per 24 hours after its initial publication. The worker rebuilds a
distance-weighted 3-nearest-neighbour model per operator and technology
from the measured TRAI IDT medians. No generated value enters the training
data. This model does not ingest user locations, towers or forecasts.

For each measured target, withhold its entire 2 × 2 grid block. The model
abstains unless three neighbours within two cell widths agree on signal
class, span at most 12 dB and include one directly adjacent cell. Require
40 eligible held-out predictions in at least 12 blocks, 80% class accuracy
and mean absolute error at most 8 dB per layer. Tests measure local
interpolation performance on eligible cells. They cannot establish service
availability in remote unmeasured areas. Review the per-layer sample sizes,
eligible counts, errors and decisions in idt_cloud.regions.metrics. Inspect
`select public.idt_region_job('status')` as a project administrator.

The private storage bucket holds signed gzip packages. Each RGN1 package
binds its region and version to its payload. The IDT1 records inside use a
zero sample count only for estimates. In those rows the first-day field
holds the validation accuracy percentage for the layer. Estimates have no
measurement dates. Raw timestamp medians remain in Postgres under the
existing collection limits. The original nationwide feed serves older apps.

New Android builds request coarse region IDs and cache versions when
planning or rerouting. The coverage endpoint receives no route geometry.
Up to 64 recently requested regions are checked in the background. A
verified replacement supersedes its predecessor atomically. Routing can
finish before the download on slow connections. Replan for late updates.
Saved trips preserve their snapshot. Solid lines show measurements, dashed
colours show estimates and grey indicates insufficient evidence. Any
measured technology for the selected operator overrides an estimate.
All-operator comparisons also prefer measurements. Test the model with
`node --experimental-strip-types tool/test_history_regions.mjs`.

Keep the DPAPI signing backup and the Windows profile. The matching key is
stored as HISTORY_SIGNING_PKCS8 in Supabase Edge Function secrets. These
are shared across the project, so restrict deployment access. The scheduler
uses Vault for its job token. Never log either credential. To pause collection
use `select cron.alter_job(jobid,active:=false) from cron.job where
jobname='signalsafe-idt-v1'` and use true to resume. Inspect
`select public.idt_worker('status')` as project admin. No client role can
call this RPC. Migration of the initial PC sample medians is complete.

Collection pauses at 340 MB database usage, 750 MB object storage or
more than 235,000 cell layers. Public responses share a daily 16 MB payload
budget and 2,000 budget checks. A full download uses two checks. Over-budget
phones retry later. These safeguards cannot meter the whole organization's
egress, unrelated services, or rejected Edge Function invocations.

Install a sync-enabled Android build once and open it. Connected jobs run
on launch, on reconnection while the process is alive, and approximately
every six hours subject to Android scheduling. Successful checks are
throttled for ten minutes. Phones send their snapshot version and skip
unchanged downloads. The app verifies signatures, version and record format
before replacing its private offline file. New route calculations use the
latest verified data. Saved route summaries retain their original results.
The APK includes a fallback. The dashboard shows publication verification
without collecting device receipts. Cloud publication stops below 4 MB.
Select a route to see measured and unknown distances by network, or All India
to see the national sample counts and dates.

Each road edge is cut at the same grid boundaries used for the measurement
audit. In each roughly 250 m cell, group readings by timestamp and use the
median of daily medians for each technology. Where both 4G and 5G are present,
the colour reflects the stronger measured median. Green starts at −95 dBm,
fair starts at −110 dBm and lower values are weak. The all-network view uses
the strongest measured carrier in that cell. An empty cell stays unknown.
A reading somewhere in the cell does not establish service at every point.
Route totals count a repeated cell only once for sample counts. These are
historical observations, with no terrain model or operator-map gap filling.

### Main Android app

On Android 12+, sign in to a confirmed SignalSafe account and open **Profile →
Community coverage**. Enable **Contribute coverage** to share future sessions.
**Record during navigation** is a separate choice. Guests can record locally.
Changing accounts stops recording and clears the previous upload queue.
Remaining private files stay separated on the phone. Older paired-app
sessions are never silently contributed. The standalone app retains pairing.

Both Android apps delete a queued recording once the server confirms the
upload and the phone verifies the file still matches the uploaded bytes.
The main app checks the trip ID and the standalone app checks the encrypted
payload hash. This confirms server receipt before research import. Failed
uploads stay queued for automatic retry while sharing remains authorized.
If cleanup is interrupted after the receipt is saved, the next job can finish
deletion locally. Offline coverage history, manual exports and recordings
without a queue entry remain untouched.

A Supabase RPC checks account identity and stores consent notice `india-v1`
and the hash of a device-specific write key. The background job encrypts each
trip for the receiver and posts to `community-drive`. The receiver uses its
local DPAPI-protected private key. Preserve this key across updates.
The dashboard keeps the precise route on the research computer and does not
display contributor emails. Treat this computer as sensitive.

Turn off contributing to stop uploads from this phone. Use **Withdraw all
contributions** while online to delete the account's cloud grants and queued
packets. The running receiver checks for revoked grants every two minutes,
removes their trip files and triggers a rebuild from remaining observations.
Account deletion also removes grants. Phone copies, manual exports and prior
published aggregates are separate. Device uploads are capped at 24 per day.
Account authentication does not verify the truth of individual readings.

### Standalone development build

Build the standalone Android 12+ research app on Windows with
`powershell -ExecutionPolicy Bypass -File tool/field/build.ps1` using a JDK,
Android SDK 36 and build tools 36.0.0. The debug-signed APK is in
`build/field/SignalSafe-Field.apk`. Only the separate `-Smoke` build includes
instrumentation for a disposable emulator. Keep the test APK off real phones.

Choose the default data SIM before starting. While parked, check consent,
start a session and allow precise location, phone state and notifications.
Look for GPS fixes before leaving. Stop in the app or notification. Recording
stops after four hours or on process loss. Device power controls may interrupt
sampling. Unsynced sessions remain in private phone storage. Version
1.1 adds optional Internet sync. For manual transfer, export one trip to
a local folder, transfer it by USB and choose **Import trip CSV** in the
desktop dashboard. Cloud providers in the export dialog can upload the file.

### Pair once for automatic sync

Install the new APK over the existing version to retain private recordings.
Choose **Field measurements → Pair phone** on the local dashboard. In the app,
choose **Pair with dashboard**, enter the code and enable sync. The code is a
long-lived secret. Keep it private. Only sessions started with sync enabled
are queued. Export older trips manually if desired. Turning off sync clears
pending uploads. Previously sent or in-flight trips can still arrive.

Android schedules uploads of finished trips on a connected network, including
metered mobile data. Power saving, network restrictions and force-stop can
delay work. Reopen the app to reschedule. The phone encrypts each CSV using
AES-256-GCM with a fresh nonce. The private Supabase bucket stores ciphertext
with file size and timing metadata until acknowledged. The dashboard receiver
checks every two minutes while running. After successful decryption and local
import it removes the remote object. Duplicate session IDs with identical
bytes count once. Rejected packets remain queued for review. Check receiver
status on the dashboard. Phone upload success only indicates relay receipt.

The receiver key file is protected with Windows DPAPI in
`%LOCALAPPDATA%\SignalSafe\Field\receiver.dpapi`. Keep the Windows profile
and keys safe. Losing them can make queued data unrecoverable. Do not commit
or distribute the pairing code. The relay checks independent write and read
token hashes. To set up a fresh deployment, `python tool/field_sync.py provision`
creates local credentials and a hashes-only env file. Configure those hashes
on the target project, deploy only `field-sync`, then run
`python tool/field_sync.py init` to initialize its private bucket. The relay
URL is fixed in Sync.java and field_sync.py. Do not replace a live receiver's
hashes when adding a phone. Pair it with the existing receiver.

The desktop watcher also accepts original exported files copied directly to
`%LOCALAPPDATA%\SignalSafe\Field\inbox`. It checks for changes every 30 seconds
while the dashboard server runs. Keep this folder private. Delete a session
CSV or CSV.GZ file to withdraw it from subsequent results. Delete any exported copies separately.
The report `service_gaps.csv` contains approximate cell centers and dates.
New imports use gzip. The local data is not encrypted at rest by the pipeline.
Keep the Windows profile and exported files private.

Each session includes a random ID, Unix milliseconds, GPS and accuracy, SIM
and network operator codes, registration state, Android's active cellular
validation status, LTE RSRP, NR SS-RSRP, signal age in ms and mock flag.
Missing signal remains unknown. These are passive observations. They cannot
prove a call failed or establish an outage on all networks. Mock filtering
and schema checks cannot authenticate a submitted CSV.

For each current route model the watcher compares fresh readings with the
nearest same-carrier, same-technology route point within 150 m. Only available
predictions are scored. One mean of trip medians per point per IST day contributes to MAE
and disagreements at −110 dBm. No-service records have no dBm target.
The national gap report requires at least three accurate fixes spanning 10 s
in one grid cell with no interval over 15 s. Out-of-service or emergency-only
states qualify unless Android reports validated cellular data. A recurring
gap needs separate sessions on different IST dates at least six hours apart.
Any service observation in that cell for the carrier makes the result mixed.
TRAI corroboration matches carrier and grid cell across technologies.
Run `python tool/test_field_checks.py` for offline checks.

### Incremental indexing and calibration

The dashboard starts `tool/coverage_index.py` on Windows. It checks the
immutable TRAI signal batches produced by the map audit every 90 seconds.
Each batch commits its deduplication keys, H3 totals and checkpoint together
in `national.sqlite`. This index covers only available dated LTE and NR
measurements. The gap detector retains its existing grid and service criteria.
Original downloads and pilot inputs remain unchanged.

Both indexes live in `%LOCALAPPDATA%\SignalSafe\Field`. Their coverage views
contain counts, mean signal, readings below −110 dBm and most recent date
by operator, technology and H3 cell. Resolution 10 cells roll up to parents
9, 8 and 7. Filter to one resolution before summing. The dashboard exports
Zstandard-compressed Parquet snapshots. They summarize the observations
and cannot reconstruct the raw trips. The SQLite indexes use additional disk.

New paired imports are stored losslessly as `.csv.gz`. Existing CSVs stay
readable. A repeated session ID with changed content is rejected on upload.
The field index hashes normalized observations without the session ID to
avoid counting copies twice. The IDT index uses timestamp, coordinates,
operator, technology and signal. Neither key authenticates a device.
There is no automatic raw-data expiry. Removing or changing a trip rebuilds
the local handset index from the remaining files, including the corrections.
The dashboard never deletes the original TRAI downloads.

For each V3 route, network and two-kilometre section, the local candidate
learns an additive error correction. A stable hash reserves roughly one in
five handset sessions for validation. This separates trips but cannot
guarantee distinct devices. Group readings by trip, route point and IST day,
then average the trip medians at each point and date. At three training
point-days spanning two dates, fit a ridge intercept with five zero-residual
prior observations and a ±12 dB limit. Fit only the sections touched by new
training data. A changed V3 run invalidates that route's corrections.
Holdout errors compare the original and adjusted V3 predictions on the
same samples. The CSV reports offsets for supported points only.
No handset records enter the underlying V3 forest.

### Publishing to SignalSafe

Keep the dashboard running on the machine with the protected publisher key.
The field watcher checks after trip or model changes and every five minutes.
For each operator and technology on a 2 km section, it requires at least five
held-out road point and date pairs spanning two trips and two dates. Whole
trips are held out, though the same device may contribute other trips.
Adjusted mean absolute error must decrease without increasing the count of
estimates at or above −110 dBm where measured signal is below −110 dBm.

The publisher replaces the feed when qualifying points change, removing
regressions, and refreshes it daily. It verifies the returned content hash.
Only V3 road coordinates, network identifiers and approved signal estimates
are included in each row. Check **App predictions** for verification and
per-route decisions. A failed check retries without declaring a live release.

The default Android app checks every five minutes during route preview
or navigation. Offline forecasts may persist for seven days, including
withdrawn predictions until the next successful refresh. Forecasts are
separately labelled and do not drive safety alerts or route ranking.
An explicit `--dart-define=SIGNAL_SOURCE=history` disables the forecast feed.

These workers run on one PC. Directory reconciliation, snapshot exports
and withdrawal rebuilds still scale with the local dataset. Run
`python -m unittest discover -s tool -p "test_field*.py"` for isolated tests.

## V4 national training and automatic releases

Start the local dashboard with `powershell -File tool/start_dashboard.ps1`.
The dashboard starts missing workers with the project dependencies in
`build/trai/deps`. Both V4 workers hold a Windows file lock. The UDT collector
and training worker continue if the browser closes. The dashboard process
runs the publisher. Keep it running for feed verification and withdrawal.

### Data and schedule

* `tool/udt_india.py` uses the existing Indian land tile plan and all four
  operators. TRAI returns zoom 15 attributes inside zoom 10 tiles. We keep
  H3 resolution 10 only. The dashboard compares route cache keys currently
  inside surveyed tiles. These are presence checks, not comparisons of values.
  Border tiles may contain observations outside India. The survey does not
  imply that every location is measured. The route zoom 15 collector remains
  separate. Completed tiles persist in `data/india/v4/udt.sqlite`.
* `tool/v4_data.py` keeps IDT daily medians of batch medians per approximate
  250 m bin and UDT P50 per network and H3 cell. Route UDT wins duplicate
  keys. UDT has no reliable observation date. Rows have different granularities.
  The downloadable Parquet includes assignment before distance exclusions.
* `tool/v4_train.py` checks every minute. A new route with a ready V3
  baseline or a changed baseline triggers a rebuild. New inputs are batched
  after 30 minutes from the last successful snapshot. Daily reevaluation
  keeps the feed current. Each run fits fresh forests using cached input
  batches. The latest snapshot pointer changes only after all comparisons
  finish. Training retries after failures.
* The V4 working directory has optional marker files named `pause-udt`,
  `pause-training`, `pause-publishing` and `stop`. Pausing publishing
  removes V4 eligibility on the next publisher check. The field pipeline
  still evaluates handset releases. Remove the marker to resume. Restart
  the dashboard after removing `stop` or resolving an access denial.

### Validation and interpretation

The split uses fixed approximate 2 km geographic blocks across sources,
with separate training, calibration and test roles. Training points within
250 m of reserved observations are excluded. Model inputs are projected
location, downsampled Copernicus surface elevation, relief and a missing
terrain indicator. Each operator and technology has a national Extra Trees
model with a distance-weighted local residual correction. The calibration
radius is the empirical 90% absolute error bound by support distance, with
at least 30 calibration rows. It is not a guarantee for any individual road.

The temporal diagnostic fits dated 2025 IDT and evaluates reserved 2026 IDT.
Source-transfer tests fit one source and evaluate the other. These are
separate experiments. The split is reused for monitoring, so future unseen
trips remain valuable. Repeated daily observations are not independent
locations. Road scoring takes a median per matched road position within
150 m. For each available length we remove training observations within
500 m of up to four data-rich road stretches and refit for that experiment.
Missing scores indicate insufficient matching samples.

The comparator freezes a V3 version and replays its feature recipe without
reserved blocks. Its original saved estimates provide an additional veto
because that version may have used the test observations. A V4 route layer
needs 30 paired positions across five road sections, five weak positions,
at least 0.25 dB lower MAE, no higher P90 or false-safe count, and at least
80% weak recall. The dated test needs 30 observations with MAE at most
10 dB and the spatial calibration coverage must reach 85%. These are initial
engineering thresholds. The source-transfer results are diagnostic.

The publisher requires an error radius of at most 15 dB that does not
straddle −110 dBm. Ordinary points need support within 1 km. Unsupported
stretches require a passing route layer plus actual gap and masked road
checks in `tool/v4_model.py`. Networks without a V3 road grid remain
research-only. The dashboard reports eligible network gaps before handset
vetoes. V4 expires after 48 hours without a refreshed snapshot. Opt-in
held-out observations and service gaps can veto a V4 point. Approved
handset corrections take precedence. Public rows always use the existing
V3 road grid and feed schema. The Android app still applies its own cache
expiry. Model diagnostics and handset locations are never added to the feed.

### Weak signal screening

Every V4 snapshot runs a second classifier for weak signal below −110 dBm.
A balanced Extra Trees model, neighbouring weak labels from training only
and the V4 estimate rank additional candidates within 1 km. The score is
not a probability. The threshold is picked on calibration data, limiting
extra false positives to 4% of non-weak observations. On the spatial test
the screen must improve balanced accuracy, recover more weak observations,
respect the same false alarm rate budget and find at least one additional
weak observation per three extra false alarms. These are selection results
on the monitored holdout, not an independent prospective performance claim.

When route comparisons add more than two false alarms per extra weak
position the route falls back to ordinary V4 flags. This is a veto on
the additional detector. No dBm value is invented. Extra warnings, weak
observations or short spells prevent an optimistic V4 point from release.
Historical measurements, including reserved ones, are consulted only for
the evidence display and release veto after scoring. Raw IDT spells require
three distinct weak timestamps in one network bin within 30 seconds. They
need not come from the same device or indicate continuous loss of service.

The dashboard serves /risk-india.csv for observed network bins,
 /risk/short.csv for short spells and /risk-<route>.csv for road candidates.
Counts overlap. A single operator or technology can be weak while another
is usable. Service loss requires separate field evidence. New routes enter
the same checks once a V3 baseline is available.

### Remote-area radio models

The dashboard starts `remote_land.py` for one offline pass over the cached
India OSM extract. It rasterizes forest and woodland polygons to a 1/1200
degree grid. The raster measures mapped woodland occupancy only. Missing
polygons can indicate incomplete mapping. Attribution © OpenStreetMap
contributors, ODbL, https://www.openstreetmap.org/copyright.

The `remote_woods.py` worker caches the 16× overview of ESA WorldCover
2021 v200 (CC BY 4.0, https://doi.org/10.5281/zenodo.7254221). Classes 10
and 95 indicate tree cover or mangroves. Samples without satellite data
fall back to OSM. Local cover is sampled within three overview pixels.
The CSV includes satellite source fractions for the path and local area.
These are tree-cover proxies, not tree height or measured canopy density.
Tiles returning HTTP 404 appear as unavailable. The worker checks new
routes every two minutes and retries other failures after 30 minutes.

The separate `remote_model.py` watcher evaluates each completed V4 snapshot
on the same spatial partitions and training rows. It uses registered road
grids automatically. Stop the worker at its next cycle with a marker in
`data/india/remote/stop`. Remove it and restart the dashboard to resume.
The current pointer advances after all route files are written. Download
profiles at `/radio-<route>.csv`. Coordinates are road grid positions.

The model uses historical OpenCellID positions, collapsed at four decimals
by operator and radio. A nearby LTE site can proxy 5G co-location. This
is not evidence of a particular serving site. Nominal frequencies of
1800 and 3500 MHz, a 1.5 m receiver and a 30 m transmitter are assumptions.
49 samples per path use the Copernicus surface resampled to 1/1200 degree.
Features include spherical distance, nearby site count, free-space loss,
dominant single-edge diffraction with effective Earth radius 4/3, fraction
of obstructed samples, local and path woodland fractions and wooded path
length. Tree attenuation is learned, with no fixed dB per tree. See ITU-R
P.526, https://www.itu.int/rec/R-REC-P.526/en. Surface data may include
vegetation or buildings. Neither frequency nor antenna height is measured.

The new model learns signal strength in dBm. Its blend with V4 is selected
on the calibration rows, penalising optimistic mistakes. The spatial test
compares the original, trial and blended predictions at the same points
over 1 km and at most 25 km from training evidence, with a complete path
to a proxy within 25 km. Selection requires at least 50 remote observations,
five weak ones, 0.1 dB lower mean absolute error, no worse 90th percentile
error and no more missed weak observations. Reuse of the spatial split
makes these screening results, not an independent prospective guarantee.

Route comparisons use held-out observations within 150 m, one median per
road position. A regression in route MAE or weak misses blocks the new
estimate locally. Selected research rows also require an error bound from
at least 30 calibration observations in the matching distance band.
An empty bound or estimate denotes insufficient support. Do not sum route
kilometres across networks. These research outputs stay separate from
the app release feed and do not certify coverage or a lack of service.

### Updating mobile site evidence

The local dashboard starts `tower_watch.py`. A baseline scan of the
Geofabrik India extract keeps only explicitly mobile features for model
input. Daily Geofabrik change files advance a saved sequence for nodes.
Way centroids use the base extract, with deletions and explicit removals
handled during updates. Node edit dates do not establish installation date,
technology, or positional accuracy. Attribution © OpenStreetMap contributors,
ODbL, https://download.geofabrik.de/asia/india.html.

Every two minutes the watcher checks the route collectors' optional
OpenCellID API results, the existing nationwide OpenCellID snapshot importer
and local CSV files under `data/india/tower_updates/licensed`. Only put
records you have permission to use there. The required header is

```csv
family,radio,lat,lon,source,date,accuracy_m,license
```

Use airtel, bsnl, jio or vi, LTE or NR, decimal WGS84 degrees, source name,
ISO observation date, estimated accuracy in metres and licence identifier.
The import accepts records from 18 April 2023 to the present with reported
accuracy from 0 to 250 metres. This filter is not a survey or independent
verification. The source and licence remain in the private input file.
Removing an input file triggers a rebuild. The existing route API collector
uses OPENCELLID_TOKEN when configured. Keep credentials outside this tree.
OpenCellID data is attributed under CC BY-SA 4.0, https://opencellid.org.

A change in site evidence triggers an automatic remote-model comparison
including all routes with V4 snapshots. Updated technology-specific and
generic proximity features stay separate. The previous selected model and
the trial use identical training and test rows. The radio improvement rules
apply against both V4 and the prior selection. Check the tower panel for
model decisions. A map match does not prove the coordinate of a serving
antenna. Counts refer to positions, not independent physical towers.

The local /nr-leads.csv audit matches dated IDT 5G bins from 2025 onwards
with median signal at least −85 dBm to the nearest historical same-operator
LTE location within 250 m. Require two distinct dates. The output contains
historical LTE coordinates. There is no serving-cell attribution. This
descriptive report includes test observations and never enters training,
validation or the production feed. It is regenerated with the remote model.

## How the app fills route gaps

For each operator, the route checks local drive tests first. It then looks
for an aggregated UDT cell centre within 45 m. UDT uses the strongest
available 4G or 5G median per operator and cell. These historical readings
can differ from reception at the road or on a particular phone.

Approved predictions come next. The terrain layer requires matching model
versions, a passing validation result and a supported estimate within 125 m
whose uncertainty interval stays inside one signal band. The app shows
predictions with dashes. For gaps in the India grid, a separate offline
Extra Trees model estimates signal strength from location for each carrier.
It learns the strongest technology median per measured cell. It cannot infer
outages or account for local obstructions. Regional predictions stay eligible
for gap collection and never enter the measurement counts. The timeline labels
them separately. Outside the grid or without the model, unresolved strength
remains unknown.

Run `python tool/train_regional_signal.py` to validate on held-out geographic
blocks and rebuild `assets/history/regional.bin`. The history exporter also
refreshes the model after a snapshot update. A new app build picks up the
updated asset.

The local dashboard starts tool/app_evidence.py --watch alongside V4.
It checks for new registered routes every 90 seconds and rebuilds the
offline bundle about every 30 minutes. Only changed regions are uploaded.
The Android app uses the bundled snapshot and checks for signed updates
on route searches, at most once per six hours per successfully checked
region in a session. A slow update can appear on the next search.
The dashboard lists the full map footprint. App distance totals remove
overlaps so each stretch counts once per operator.

Adding a route through the dashboard registers the full corridor for
collection and model evaluation. Ordinary app searches request regional
packages and queue coarse tiles for gaps without registering a named route.

## Local interpolation checks

The wide-area V4 and V5 models keep their existing acceptance tests. A
separate local estimator runs when the evidence publisher rebuilds. It uses
only the current V4 snapshot of IDT medians, separately for each operator
and technology. Every occupied grid cell has a deterministic role across
dates. Three fifths provide anchors, one fifth calibrates error and one fifth
tests the resulting bands. These are spatial interpolation checks within
surveyed corridors. They cannot establish accuracy on a future trip or a
road far from any surveyed area.

The estimator weights two consistent, distinct cells by inverse distance.
They must lie on opposing sides of the point within 500 m and pass terrain
checks. The calibrated 90th percentile error radius must fit inside the
predicted band. A band needs at least 30 calibration cells and 30 accepted
test cells across five or more 2 km blocks, at least 85% correct bands, mean
absolute error at most 8 dB, 90th percentile error at most 15 dB, and zero
weak cells predicted as non-weak in the accepted test subset.

After testing, the estimator uses all available IDT anchors for production.
Nearby weak observations can veto optimistic estimates. The app only uses a
prediction within its 125 m matching radius after looking for measurements.
The dashboard reports candidate points before overlaps, separately from the
distance the app actually colours. Neither the local test nor a blue map
line verifies a dead zone.

## Long-distance research model

The local dashboard starts tool/long_distance.py --watch alongside the
propagation worker. The worker checks every 90 seconds for a matching V4
and radio snapshot. New registered routes enter after the upstream models
finish. An ordinary phone search only queues coarse gaps. The last complete
report stays visible during training. No long-distance estimates enter the
phone feed.

For each operator and technology, national Extra Trees models learn a
terrain-only reference and a radio prior from training rows outside all
registered corridors. Inputs include historical site distances, nominal
path loss, terrain diffraction, obstruction and woodland. A 5G path can use
an LTE site proxy. Actual transmitter power and the serving cell are unknown.
A second model learns route corrections from operator masks, road slope,
turns and out-of-window training residuals. The reference gets the same
correction procedure with terrain and position alone.

Each length uses complete, non-overlapping windows from kilometre zero.
The final incomplete tail is excluded. Up to four folds hide every fourth
window together. Training excludes the hidden path and a buffer even where
the road doubles back. The national prior excludes every study corridor.
A route position receives one median vote per layer from held-out IDT
and UDT readings within 150 m. A supported test requires a usable radio
profile. The dashboard pools absolute errors by tested position, separately
for each gap length. Positions repeat across lengths. A tested 50 km window
can contain only a few readings. It does not establish accuracy everywhere
in the window, or at a distance of 50 km from the nearest observation.

Separate calibration positions set an absolute error radius and the warning
threshold. The warning budget targets 15% false alarms on calibration data
while preserving all raw weak predictions. Hidden-test warning rates can
differ. A warning never changes the predicted signal strength. The research
screen requires three windows with centre observations, 30 test positions,
five weak examples, calibrated uncertainty within 15 dB, MAE at most 8 dB,
P90 at most 15 dB, at least 90% raw weak recall, at most 20% warning false
alarms and improved performance against the terrain-only reference.

Under data/india/long_distance the current.json file identifies a completed
run. Its hidden.parquet records the paired hidden readings and predictions,
and research.parquet contains estimates at unmeasured study positions.
Unsupported positions have no research estimate. The last two completed
runs are retained. Set a stop file in this directory to stop the worker
after its current cycle.

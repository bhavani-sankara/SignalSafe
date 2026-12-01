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
export SUPABASE_URL=https://qklgdscmtmfbgcfstyha.supabase.co
export SUPABASE_SECRET_KEY=...   # your terminal only, never the app or the repo
python3 tool/import_opencellid.py 404.csv.gz 405.csv.gz --bbox 77,15,81,19 --rebuild
```

The app uses it only when built with `--dart-define=SIGNAL_SOURCE=coverage`.

## Known limits

- Tower ranges in OpenCellID are rough, and many Indian rows are old (2016 GSM).
- There's no terrain yet. SRTM elevation for line-of-sight is the obvious next step if the team keeps this.
- iPhones can't read signal strength, so readings come from Android only.

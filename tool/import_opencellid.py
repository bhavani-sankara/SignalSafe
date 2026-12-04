#!/usr/bin/env python3
"""Imports cell towers from an OpenCellID CSV export into Supabase `towers`,
then (optionally) rebuilds signal coverage for the imported area.

Part of signal coverage v1, which is ONE candidate approach (see
supabase/migrations/*_signal_coverage.sql). Run it on your computer:

    # count what would be imported, nothing is uploaded
    python3 tool/import_opencellid.py 404.csv.gz --dry-run

    # upload (secret key from Supabase > Project Settings > API keys;
    # keep it in your terminal, never in the app or the repo)
    export SUPABASE_URL=https://kpuzcbwuhvngebbixgbc.supabase.co
    export SUPABASE_SECRET_KEY=...
    python3 tool/import_opencellid.py 404.csv.gz 405.csv.gz --bbox 77,15,81,19 --rebuild

Reads both the official OpenCellID headers (radio,mcc,net,area,cell,unit,
lon,lat,range,samples,...) and the shorter export style
(radio,mcc,mnc,lac,cid,long,lat,range,sample,...). Plain or .gz.
"""

import argparse
import csv
import gzip
import io
import json
import math
import os
import sys

RADIOS = {"GSM", "UMTS", "CDMA", "LTE", "NR"}
ALIASES = {
    "net": "mnc", "area": "lac", "cell": "cid", "lon": "long",
    "samples": "sample", "lng": "long",
}


def norm_header(h):
    h = h.strip().lower()
    return ALIASES.get(h, h)


def tower(rec):
    """One CSV record (dict with normalised keys) -> a towers row, or None."""
    radio = (rec.get("radio") or "").strip().upper()
    if radio not in RADIOS:
        return None
    try:
        mcc = int(rec["mcc"])
        mnc = int(rec["mnc"])
        lat = float(rec["lat"])
        lng = float(rec["long"])
        area = int(rec.get("lac") or 0)
        cid = int(rec["cid"])
    except (KeyError, ValueError):
        return None
    if not (-90 <= lat <= 90 and -180 <= lng <= 180) or (lat == 0 and lng == 0):
        return None
    # Indian MNCs are 2 digits on 404 and 3 on 405 (e.g. 404-02, 405-857).
    # Elsewhere keep at least 2 digits; the CSV drops leading zeros.
    op = f"{mcc:03d}-{mnc:02d}" if mnc < 100 else f"{mcc:03d}-{mnc:03d}"
    try:
        rng = int(float(rec.get("range") or 0))
    except ValueError:
        rng = 0
    rng = 2000 if rng <= 0 else max(50, min(rng, 100000))
    try:
        samples = max(1, int(float(rec.get("sample") or 1)))
    except ValueError:
        samples = 1
    return {
        "radio": radio,
        "operator": op,
        "area": area,
        "cell": cid,
        "location": f"SRID=4326;POINT({lng:.6f} {lat:.6f})",
        "range_m": rng,
        "samples": samples,
    }


def inside(row, bbox):
    if bbox is None:
        return True
    w, s, e, n = bbox
    lng, lat = map(float, row["location"].split("(")[1].rstrip(")").split())
    return w <= lng <= e and s <= lat <= n


def read(path):
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", newline="", encoding="utf-8", errors="replace") as f:
        reader = csv.reader(f)
        header = [norm_header(h) for h in next(reader)]
        for values in reader:
            yield dict(zip(header, values))


def boxes(bbox, size=2.0):
    """Splits a box into <= size x size pieces (rebuild_coverage's limit)."""
    w, s, e, n = bbox
    nx, ny = max(1, math.ceil((e - w) / size)), max(1, math.ceil((n - s) / size))
    for i in range(nx):
        for j in range(ny):
            yield (w + (e - w) * i / nx, s + (n - s) * j / ny,
                   w + (e - w) * (i + 1) / nx, s + (n - s) * (j + 1) / ny)


def post(url, key, path, payload, prefer):
    import requests

    res = requests.post(
        url.rstrip("/") + path,
        headers={
            "apikey": key,
            "Authorization": f"Bearer {key}",
            "Content-Type": "application/json",
            "Prefer": prefer,
        },
        data=json.dumps(payload),
        timeout=300,
    )
    if res.status_code >= 300:
        sys.exit(f"{path} failed: {res.status_code} {res.text[:300]}")
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("files", nargs="+")
    ap.add_argument("--bbox", help="west,south,east,north to keep")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--rebuild", action="store_true", help="rebuild coverage for --bbox after upload")
    args = ap.parse_args()
    bbox = tuple(map(float, args.bbox.split(","))) if args.bbox else None

    rows, skipped = {}, 0
    for path in args.files:
        for rec in read(path):
            t = tower(rec)
            if t is None or not inside(t, bbox):
                skipped += 1
                continue
            rows[(t["radio"], t["operator"], t["area"], t["cell"])] = t
    rows = list(rows.values())
    by_op = {}
    for r in rows:
        by_op[r["operator"]] = by_op.get(r["operator"], 0) + 1
    print(f"{len(rows)} towers ({skipped} rows skipped)")
    for op, n in sorted(by_op.items(), key=lambda x: -x[1])[:15]:
        print(f"  {op}: {n}")
    if args.dry_run:
        return

    url, key = os.environ.get("SUPABASE_URL"), os.environ.get("SUPABASE_SECRET_KEY")
    if not url or not key:
        sys.exit("Set SUPABASE_URL and SUPABASE_SECRET_KEY first (see the top of this file).")
    for i in range(0, len(rows), 1000):
        post(url, key, "/rest/v1/towers?on_conflict=radio,operator,area,cell",
             rows[i:i + 1000], "resolution=merge-duplicates,return=minimal")
        print(f"  uploaded {min(i + 1000, len(rows))} / {len(rows)}")
    if args.rebuild:
        if not bbox:
            sys.exit("--rebuild needs --bbox")
        for w, s, e, n in boxes(bbox):
            res = post(url, key, "/rest/v1/rpc/rebuild_coverage",
                       {"west": w, "south": s, "east": e, "north": n}, "return=representation")
            print(f"  coverage {w:.1f},{s:.1f} -> {res.text} squares")


if __name__ == "__main__":
    main()

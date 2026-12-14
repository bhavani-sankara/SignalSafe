"""Imports help points and landmarks from an OpenStreetMap extract into Supabase.

Reads a .osm.pbf file (like the southern-zone extract) on your own computer,
keeps the places Signal Safe cares about, and uploads them to the `pois`
table:

  help points  hospitals, police, fuel, pharmacies, mechanics
  landmarks    temples / mosques / churches, schools, colleges, bus stops,
               railway stations, villages, towns, cities, attractions

Those power "nearest hospital" and the "400 m NE of <temple>" line in SOS
messages (describe_location in the database).

Setup (once):

    pip install osmium requests

Run (from the repo folder):

    # Check what it would import, without uploading anything:
    python tool/import_osm_pois.py southern-zone-latest.osm.pbf --dry-run

    # Country extract: essentials + named towns, cities and major stations.
    # CSV export is local only, for the table editor on an empty database.
    python tool/import_osm_pois.py india.osm.pbf --essentials --dry-run --csv pois.csv

    # Upload. The service-role key is in Supabase → Project Settings → API
    # Keys → "secret". It stays in your terminal: never put it in the app,
    # in git, or in a chat.
    set SUPABASE_URL=https://kpuzcbwuhvngebbixgbc.supabase.co        (Windows)
    set SUPABASE_SECRET_KEY=sb_secret_...
    python tool/import_osm_pois.py southern-zone-latest.osm.pbf

    # Only part of the map (south, west, north, east):
    python tool/import_osm_pois.py file.osm.pbf --bbox 15.5,77.5,18.0,79.5

Running it again updates the same rows (ids are "osm:node/123"), so it's safe
to repeat after downloading a newer extract.

OSM data is © OpenStreetMap contributors, ODbL. The app must show that credit.
"""

import argparse
import csv
import json
import os
import sys

# Which OSM tags become which kind, and how well known it is (0 to 3).
# Checked in order; the first match wins.
RULES = [
    # (tag, values, kind, notable, needs_name)
    ("amenity", {"hospital"}, "hospital", 3, False),
    ("healthcare", {"hospital"}, "hospital", 3, False),
    ("amenity", {"police"}, "police", 2, False),
    ("amenity", {"fuel"}, "fuel", 2, False),
    ("amenity", {"pharmacy"}, "pharmacy", 1, False),
    ("healthcare", {"pharmacy"}, "pharmacy", 1, False),
    ("shop", {"car_repair", "motorcycle_repair", "tyres"}, "mechanic", 1, False),
    ("craft", {"mechanic"}, "mechanic", 1, False),
    ("amenity", {"place_of_worship"}, "place_of_worship", 2, True),
    ("amenity", {"university", "college"}, "college", 2, True),
    ("amenity", {"school"}, "school", 1, True),
    ("amenity", {"bus_station"}, "bus_stop", 2, True),
    ("highway", {"bus_stop"}, "bus_stop", 1, True),
    ("railway", {"station", "halt"}, "railway_station", 3, True),
    ("place", {"city"}, "city", 3, True),
    ("place", {"town"}, "town", 3, True),
    ("place", {"village", "hamlet", "suburb"}, "village", 2, True),
    ("tourism", {"attraction", "viewpoint"}, "landmark", 2, True),
    ("historic", {"monument", "memorial", "fort", "temple"}, "landmark", 2, True),
]

# What to call a help point that has no name in OSM.
FALLBACK_NAMES = {
    "hospital": "Hospital",
    "police": "Police station",
    "fuel": "Fuel station",
    "pharmacy": "Pharmacy",
    "mechanic": "Mechanic",
}


def selected_rules(essentials):
    return [r for r in RULES if not essentials or r[2] in FALLBACK_NAMES
            or r[2] in {"town", "city", "railway_station"}
            or r[1] == {"bus_station"}]


def classify(tags, rules=RULES):
    """OSM tags → (kind, notable, name), or None if we don't keep it."""
    name = (tags.get("name:en") or tags.get("name") or "").strip()
    if tags.get("access") in {"private", "no"} or tags.get("amenity") == "clinic":
        return None
    for key, values, kind, notable, needs_name in rules:
        if tags.get(key) in values:
            if not name:
                if needs_name:
                    return None
                name = tags.get("brand") or FALLBACK_NAMES.get(kind, kind.replace("_", " ").title())
            # A Wikipedia / Wikidata entry means people know the place.
            if tags.get("wikidata") or tags.get("wikipedia"):
                notable = min(3, notable + 1)
            return kind, notable, name[:120]
    return None


def subtitle(tags):
    """Emergency capability alone says nothing about opening hours."""
    parts = []
    if tags.get("opening_hours") == "24/7":
        parts.append("24h")
    for key in ("addr:city", "addr:district", "is_in:district", "addr:state"):
        value = tags.get(key)
        if value and value not in parts:
            parts.append(value)
    return " · ".join(parts[:3])


def details(tags):
    keep = ("phone", "contact:phone", "opening_hours", "emergency", "operator", "brand")
    return {k: tags[k] for k in keep if k in tags}


def row(osm_type, osm_id, lat, lng, tags, rules=RULES):
    """One pois row, or None."""
    hit = classify(tags, rules)
    if hit is None:
        return None
    kind, notable, name = hit
    return {
        "id": f"osm:{osm_type}/{osm_id}",
        "kind": kind,
        "name": name,
        "subtitle": subtitle(tags),
        "location": f"SRID=4326;POINT({lng:.6f} {lat:.6f})",
        "source": "osm",
        "notable": notable,
        "details": details(tags),
    }


def inside(bbox, lat, lng):
    if bbox is None:
        return True
    south, west, north, east = bbox
    return south <= lat <= north and west <= lng <= east


def read(path, bbox, essentials=False):
    """Resolve only the nodes needed by matching ways, not all of India."""
    import osmium  # only needed for real runs, not for the tests

    rules = selected_rules(essentials)
    pairs = [(k, v) for k, values, *_ in rules for v in values]
    ways, rows = [], []
    for obj in osmium.FileProcessor(path, osmium.osm.NODE | osmium.osm.WAY).with_filter(
            osmium.filter.TagFilter(*pairs)):
        tags = dict(obj.tags)
        if obj.is_node():
            if obj.location.valid() and inside(bbox, obj.location.lat, obj.location.lon):
                item = row("node", obj.id, obj.location.lat, obj.location.lon, tags, rules)
                if item:
                    rows.append(item)
        elif classify(tags, rules):
            ways.append((obj.id, tags, {nd.ref for nd in obj.nodes}))

    wanted = osmium.filter.IdFilter(ref for _, _, refs in ways for ref in refs)
    coords = {n.id: (n.location.lat, n.location.lon)
              for n in osmium.FileProcessor(path, osmium.osm.NODE).with_filter(wanted)
              if n.location.valid()}
    for osm_id, tags, refs in ways:
        if not refs or not all(ref in coords for ref in refs):
            continue
        lat, lng = [sum(axis) / len(refs) for axis in zip(*(coords[r] for r in refs))]
        if inside(bbox, lat, lng):
            rows.append(row("way", osm_id, lat, lng, tags, rules))
    return rows


def upload(rows, url, key, batch=1000):
    import requests

    endpoint = url.rstrip("/") + "/rest/v1/pois?on_conflict=id"
    headers = {
        "apikey": key,
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
        "Prefer": "resolution=merge-duplicates,return=minimal",
    }
    for i in range(0, len(rows), batch):
        chunk = rows[i : i + batch]
        res = requests.post(endpoint, headers=headers, data=json.dumps(chunk), timeout=120)
        if res.status_code >= 300:
            sys.exit(f"Upload failed at row {i}: {res.status_code} {res.text[:300]}")
        print(f"  uploaded {min(i + batch, len(rows))} / {len(rows)}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("pbf", help="path to the .osm.pbf extract")
    ap.add_argument("--bbox", help="south,west,north,east to keep only part of the map")
    ap.add_argument("--dry-run", action="store_true", help="count, don't upload")
    ap.add_argument("--essentials", action="store_true", help="only help points and major landmarks")
    ap.add_argument("--csv", help="write a UTF-8 CSV instead of uploading")
    args = ap.parse_args()

    bbox = tuple(float(x) for x in args.bbox.split(",")) if args.bbox else None
    print(f"Reading {args.pbf} (this can take a few minutes)…")
    rows = read(args.pbf, bbox, args.essentials)

    counts = {}
    for r in rows:
        counts[r["kind"]] = counts.get(r["kind"], 0) + 1
    print(f"Found {len(rows)} places:")
    for kind, n in sorted(counts.items(), key=lambda kv: -kv[1]):
        print(f"  {kind:18} {n}")

    if args.csv and rows:
        with open(args.csv, "w", encoding="utf-8", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=rows[0].keys())
            writer.writeheader()
            for item in rows:
                # Dashboard CSV imports can treat empty fields as NULL.
                writer.writerow(dict(item, subtitle=item["subtitle"] or "OpenStreetMap",
                                     details=json.dumps(item["details"], ensure_ascii=False)))
        print(f"CSV: {os.path.getsize(args.csv):,} bytes")
    if args.dry_run or args.csv:
        print("Dry run: nothing uploaded.")
        return
    url = os.environ.get("SUPABASE_URL")
    key = os.environ.get("SUPABASE_SECRET_KEY") or os.environ.get("SUPABASE_SERVICE_ROLE_KEY")
    if not url or not key:
        sys.exit("Set SUPABASE_URL and SUPABASE_SECRET_KEY first (see the top of this file).")
    upload(rows, url, key)
    print("Done.")


if __name__ == "__main__":
    main()

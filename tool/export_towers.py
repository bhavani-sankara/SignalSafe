"""Build the offline India tower index from a Geofabrik India OSM extract.

Install osmium, then run python tool/export_towers.py india-YYMMDD.osm.pbf
from the repository root. Source: https://download.geofabrik.de/asia/india.html
Data © OpenStreetMap contributors, ODbL 1.0.
"""

import json
import sys
from pathlib import Path

import osmium


def sites(path):
    # Match the live query. Do not assume every mast carries mobile signals.
    tags = osmium.filter.TagFilter(
        ("tower:type", "communication"), ("communication:mobile_phone", "yes")
    )
    ways = []
    objects = osmium.FileProcessor(path, osmium.osm.NODE | osmium.osm.WAY)
    for obj in objects.with_filter(tags):
        if obj.tags.get("communication:mobile_phone") == "no":
            continue
        labels = obj.tags.get("name"), obj.tags.get("operator")
        if obj.is_node():
            if obj.location.valid():
                yield obj.location.lat, obj.location.lon, f"node/{obj.id}", *labels
        else:
            ways.append((obj.id, labels, {n.ref for n in obj.nodes}))
    if not ways:
        return
    wanted = osmium.filter.IdFilter(ref for _, _, refs in ways for ref in refs)
    coords = {
        n.id: (n.location.lat, n.location.lon)
        for n in osmium.FileProcessor(path, osmium.osm.NODE).with_filter(wanted)
        if n.location.valid()
    }
    for osm_id, labels, refs in ways:
        if refs and refs <= coords.keys():
            lat, lon = (round((min(a) + max(a)) / 2, 7)
                        for a in zip(*(coords[r] for r in refs)))
            yield lat, lon, f"way/{osm_id}", *labels


if __name__ == "__main__":
    source = Path(sys.argv[1])
    rows = sorted(sites(str(source)))
    if not rows:
        sys.exit("No tower sites found")
    out = Path("assets/map/india-towers.json")
    with out.open("w", encoding="utf-8", newline="\n") as f:
        f.write('{"license":"© OpenStreetMap contributors, https://www.openstreetmap.org/copyright",')
        f.write('"source":' + json.dumps(source.name) + ',"sites":[\n')
        f.write(",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in rows))
        f.write("\n]}\n")
    print(f"{len(rows)} sites, {out.stat().st_size} bytes")

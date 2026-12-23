"""Export public TRAI IDT map points and a SignalSafe coverage_cells sandbox CSV.

Install mapbox-vector-tile and requests. Each preset is a separate snapshot.
"""
import argparse
import csv
from collections import defaultdict
from datetime import datetime
import gzip
import math
from pathlib import Path
import time


FAMILIES = {'1': 'airtel', '2': 'vi', '4': 'bsnl', '5': 'jio'}
LAYERS = ['1-4G', '5-4G', '2-4G', '4-4G', '1-5G', '5-5G']
AREAS = {
    'hyderabad': (12, range(2939, 2943), range(1845, 1849)),
    'corridor': (10, range(735, 737), range(461, 466)),
}
BASE = 'https://tiles.trai.gov.in/idt/data'


def geohash(lat, lon):
    alphabet = '0123456789bcdefghjkmnpqrstuvwxyz'
    x = int((lon + 180) / 360 * 32768)
    y = int((lat + 90) / 180 * 32768)
    value = 0
    for bit in reversed(range(15)):
        value = (value << 2) | (((x >> bit) & 1) << 1) | ((y >> bit) & 1)
    return ''.join(alphabet[(value >> i) & 31] for i in range(25, -1, -5))


def coordinates(z, x, y, u, v, extent):
    # Decode with y_coord_down=True so the origin is the NW corner.
    n = 2 ** z
    lon = (x + u / extent) / n * 360 - 180
    lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + v / extent) / n))))
    return lat, lon


def fetch(session, cache, layer, z, x, y):
    path = cache / f'{layer}_{x}_{y}.pbf'
    if not path.exists():
        time.sleep(0.6)
        response = session.get(f'{BASE}/{layer}-coverage/{z}/{x}/{y}.pbf', timeout=30)
        response.raise_for_status()
        data = response.content
        if data.startswith(b'\x1f\x8b'):
            data = gzip.decompress(data)
        path.write_bytes(data)
    return path.read_bytes()


def points(data, layer, z, x, y):
    import mapbox_vector_tile

    if not data:
        return
    operator, tech = layer.split('-')
    tile = mapbox_vector_tile.decode(data, default_options={'y_coord_down': True})
    group = tile[f'{layer}-coverage-idt']
    size = group['extent']
    for feature in group['features']:
        geom, p = feature['geometry'], feature['properties']
        if geom['type'] != 'Point' or p['Technology'] != tech:
            raise ValueError('Unexpected TRAI geometry or technology')
        u, v = geom['coordinates']
        if not (0 <= u < size and 0 <= v < size):
            continue  # Skip the buffer shared with neighbouring tiles.
        lat, lon = coordinates(z, x, y, u, v, size)
        stamp = (p.get('\ufeffDate') or p['Date']).lstrip("'")
        keys = ('rsrp', 'rsrq', 'sinr') if tech == '4G' else ('ssRsrp', 'ssRsrq', 'ssSinr')
        yield dict(cell=geohash(lat, lon), family=FAMILIES[operator], tech=tech,
                   lat=round(lat, 8), lng=round(lon, 8),
                   measured_at=datetime.strptime(stamp, '%d-%m-%Y %H:%M:%S').isoformat(),
                   metric='RSRP' if tech == '4G' else 'SS-RSRP',
                   dbm=p[keys[0]], rsrq_db=p[keys[1]], sinr_db=p[keys[2]],
                   source_city=p.get('City'), source_lsa=p.get('LSA'),
                   source_tile=f'{layer}-coverage/{z}/{x}/{y}.pbf')


def cells(rows):
    # Reproduce coverage v1's readings-only formula for historical experiments.
    scores = defaultdict(list)
    for row in rows:
        dbm = float(row['dbm'] or 'nan')
        if -150 <= dbm <= -30:
            scores[row['cell'], row['family']].append(max(0, min(1, (round(dbm) + 120) / 35)))
    for (cell, family), values in sorted(scores.items()):
        n = len(values)
        yield dict(cell=cell, family=family, score=round(sum(values) / n, 7),
                   confidence=round(1 - 1 / (1 + min(n, 20) * .5), 7),
                   towers_n=0, reports_n=0, samples_n=n)


def save(path, rows):
    if not rows:
        raise ValueError(f'Empty export: {path}')
    with path.open('w', newline='', encoding='utf-8') as dest:
        writer = csv.DictWriter(dest, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
    print(path, len(rows))


def main():
    import requests

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('area', choices=AREAS)
    parser.add_argument('--output', type=Path, default=Path('data/trai'))
    args = parser.parse_args()
    z, xs, ys = AREAS[args.area]
    cache = Path('build/trai') / f'z{z}'
    cache.mkdir(parents=True, exist_ok=True)
    args.output.mkdir(parents=True, exist_ok=True)
    unique = {}
    with requests.Session() as session:
        for layer in LAYERS:
            for x in xs:
                for y in ys:
                    data = fetch(session, cache, layer, z, x, y)
                    for row in points(data, layer, z, x, y):
                        unique[tuple(row.values())] = row
    rows = list(unique.values())
    save(args.output / f'{args.area}_idt_points.csv', rows)
    save(args.output / f'{args.area}_coverage_cells.csv', list(cells(rows)))


if __name__ == '__main__':
    main()

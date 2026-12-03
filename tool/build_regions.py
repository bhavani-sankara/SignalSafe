#!/usr/bin/env python3
"""Builds assets/regions.json: every country's mobile networks and emergency
numbers, from public datasets. The app has no country names in its code; it
reads this file.

    python3 tool/build_regions.py                 # download the sources
    python3 tool/build_regions.py --towers t.csv  # rank by tower counts

Sources (downloaded each run, their sha256 recorded in the output):
  * Network codes: https://github.com/pbakondy/mcc-mnc-list (MIT), a JSON copy
    of the MCC-MNC tables. Each SIM reports one of these codes.
  * Emergency numbers that dial on each country's networks:
    Google libphonenumber ShortNumberMetadata.xml (Apache 2.0).
  * What each emergency number is for (police, ambulance, ...):
    the `sos` npm package (MIT), checked against libphonenumber.
  * tool/regions/overrides.json: small hand-checked corrections, each with a
    source.

--towers takes tool/regions/towers.csv (tool/count_towers.py counts it from
an OpenCellID export, CC BY-SA 4.0) and ranks each country's networks by
their 4G/5G towers. Without
it, networks are ranked by how many 4G/5G codes they hold, which is a rough
stand-in.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import re
import sys
import tarfile
import urllib.request
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / 'assets' / 'regions.json'
OVERRIDES = ROOT / 'tool' / 'regions' / 'overrides.json'

MCCMNC_URL = (
    'https://raw.githubusercontent.com/pbakondy/mcc-mnc-list/master/'
    'mcc-mnc-list.json'
)
SHORT_URL = (
    'https://raw.githubusercontent.com/google/libphonenumber/master/'
    'resources/ShortNumberMetadata.xml'
)
SOS_URL = 'https://registry.npmjs.org/sos/-/sos-2.0.0.tgz'

# Networks that aren't for people's phones.
NOT_CONSUMER = re.compile(
    r'\b(M2M|IoT|GSM-R|railway|rail|test|testing|satellite|machine|private|'
    r'police|military|defen[cs]e|trunk|TETRA|PMR|LMR|emergency services)\b',
    re.I,
)
MAX_NETWORKS = 40  # the app shows 4; the rest go under "Other network"


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={'User-Agent': 'build-regions'})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def _num_code(mcc: str, mnc: str) -> tuple[int, int]:
    """OpenCellID writes MNC 02 as 2; the MCC-MNC list writes 02. A code
    that isn't numeric (a few list entries are '?') matches nothing."""
    try:
        return int(mcc), int(mnc)
    except ValueError:
        return -1, -1


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


# ── Networks ────────────────────────────────────────────────────────────────


def brand_key(brand: str, country: str) -> str:
    """'Verizon Wireless' and 'Verizon', 'AirTel' and 'Airtel', 'O2 (UK)' and
    'O2' are one network."""
    def key(s: str) -> str:
        s = re.sub(r'\b(wireless|mobile|mobility|cellular|telecom|ltd|inc)\b', '', s)
        return re.sub(r'[^a-z0-9&+]', '', s)

    s = re.sub(r'\(.*?\)', '', brand.lower())
    # 'China Mobile' minus 'China' minus 'mobile' is nothing: then the whole
    # name is the brand ('China Mobile' and 'China Telecom' stay apart).
    return key(s.replace(country.lower(), '')) or re.sub(r'[^a-z0-9&+]', '', s)


def clean_name(brand: str) -> str:
    return re.sub(r'\s*\((?:UK|US|USA)\)\s*$', '', brand).strip()


def build_networks(rows, towers, overrides):
    by_country = defaultdict(lambda: defaultdict(list))
    names = {}
    for r in rows:
        cc = (r.get('countryCode') or '').split('/')[0]
        if (
            r.get('type') != 'National'
            or r.get('status') != 'Operational'
            or not re.fullmatch(r'[A-Z]{2}', cc)
        ):
            continue
        brand = (r.get('brand') or '').strip()
        if not brand or brand.lower() in {'no name', 'unknown'}:
            continue
        text = ' '.join(str(r.get(k) or '') for k in ('brand', 'operator', 'notes'))
        if NOT_CONSUMER.search(text):
            continue
        key = brand_key(brand, r.get('countryName') or '')
        if not key:
            continue
        code = f"{r['mcc']}-{r['mnc']}"
        by_country[cc][key].append((code, brand, r.get('bands') or ''))
        names[cc] = r.get('countryName') or cc

    out = {}
    for cc, groups in by_country.items():
        ov = overrides.get('networks', {}).get(cc, {})
        # OpenCellID has no recent 4G/5G cells for some countries (India
        # included). There the tower counts say nothing, so the country keeps
        # the stand-in ranking instead of losing every network.
        counted = bool(towers) and any(
            towers.get(_num_code(*c.split('-')), 0)
            for codes in groups.values()
            for c, _, _ in codes
        )
        drop = set(ov.get('drop', []))
        nets = []
        for key, codes in groups.items():
            # The most common spelling of the brand.
            brands = [b for _, b, _ in codes]
            brand = max(set(brands), key=brands.count)
            if brand in drop:
                continue
            modern = sum(1 for _, _, b in codes if re.search(r'LTE|5G|NR', b))
            # Without tower counts: big networks run 5G and many bands, small
            # regional ones a few. A rough stand-in for real coverage.
            bands = max(len([x for x in b.split('/') if x.strip()]) for _, _, b in codes)
            has5g = any(re.search(r'5G|\bNR\b', b) for _, _, b in codes)
            score = (
                sum(towers.get(_num_code(*c.split('-')), 0) for c, _, _ in codes)
                if counted
                else (100 if has5g else 0) + bands
            )
            if modern == 0 and not (counted and score):
                continue  # 2G/3G only and no 4G/5G towers: gone or going
            # A 4G network with no towers counted still goes in, last, so its
            # SIM codes keep mapping to it (towers.csv is a sample, not a
            # census).
            main_code = next(
                (c for c, _, b in codes if re.search(r'LTE|5G|NR', b)), codes[0][0]
            )
            ids = {brand_key(k, ''): v for k, v in ov.get('ids', {}).items()}
            nm = {brand_key(k, ''): v for k, v in ov.get('names', {}).items()}
            if brand_key(brand, '') in {brand_key(x, '') for x in drop}:
                continue
            nets.append(
                {
                    'id': ids.get(brand_key(brand, ''), main_code),
                    'name': nm.get(brand_key(brand, ''), clean_name(brand)),
                    'codes': sorted({c for c, _, _ in codes}),
                    '_score': score,
                }
            )
        nets.sort(key=lambda n: -n['_score'])
        # Without tower counts for this country, a sourced order from
        # overrides.json wins (ids listed first, in order).
        order = [] if counted else ov.get('order', [])
        nets.sort(key=lambda n: order.index(n['id']) if n['id'] in order else len(order))
        nets = nets[:MAX_NETWORKS]
        for n in nets:
            del n['_score']
        if nets:
            out[cc] = {'name': names[cc], 'networks': nets}
    return out


# ── Emergency numbers ───────────────────────────────────────────────────────


def dialable(pattern: str) -> list[str]:
    """Every 2-4 digit number the libphonenumber pattern accepts."""
    rx = re.compile(re.sub(r'\s+', '', pattern))
    found = []
    for n in range(2, 5):
        for i in range(10**n):
            s = str(i).zfill(n)
            if rx.fullmatch(s):
                found.append(s)
    return found


def build_emergency(short_xml: bytes, sos: dict, overrides):
    root = ET.fromstring(short_xml)
    out = {}
    for t in root.find('territories'):
        cc = t.get('id')
        e = t.find('emergency')
        if e is None or not re.fullmatch(r'[A-Z]{2}', cc or ''):
            continue
        works = dialable(e.findtext('nationalNumberPattern') or '')
        if not works:
            continue
        info = sos.get(cc, {})
        ov = overrides.get('emergency', {}).get(cc, {})

        def first(kind):
            if kind in ov:
                return ov[kind]
            for v in info.get(kind, []):
                if v.get('value') in works and v.get('type') in ('All', 'GSM'):
                    return v['value']
            return None

        # The main number: what the country calls its emergency number
        # (911, 999, 000), else 112 where it works, else the first that does.
        dispatch = [
            v['value']
            for v in info.get('Dispatch', [])
            if v.get('value') in works and v['value'] != '112'
        ]
        main = dispatch[0] if dispatch else '112' if '112' in works else None
        numbers = [{'number': main, 'label': 'Emergency'}] if main else []
        for kind in ('Police', 'Ambulance'):
            n = first(kind)
            if n and all(x['number'] != n for x in numbers):
                numbers.append({'number': n, 'label': kind})
        if not numbers:
            # No single number and no labels we trust: the one that dials.
            numbers = [{'number': works[0], 'label': 'Emergency'}]
        out[cc] = numbers
    return out


# ── Main ────────────────────────────────────────────────────────────────────


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--towers', help='CSV of mcc,mnc,towers to rank by')
    ap.add_argument('--out', default=str(OUT))
    args = ap.parse_args()

    overrides = json.loads(OVERRIDES.read_text())
    mccmnc = fetch(MCCMNC_URL)
    short = fetch(SHORT_URL)
    sos_tgz = fetch(SOS_URL)
    with tarfile.open(fileobj=io.BytesIO(sos_tgz)) as tar:
        f = tar.extractfile('package/data/numbers_data.json')
        sos = json.load(f)

    towers = {}
    if args.towers:
        with open(args.towers, newline='', encoding='utf-8-sig') as f:
            for row in csv.DictReader(f):
                towers[_num_code(row['mcc'], row['mnc'])] = int(row['towers'])

    nets = build_networks(json.loads(mccmnc), towers, overrides)
    emergency = build_emergency(short, sos, overrides)

    countries = {}
    for cc in sorted(set(nets) | set(emergency)):
        countries[cc] = {
            'name': nets.get(cc, {}).get('name', cc),
            'networks': nets.get(cc, {}).get('networks', []),
            'emergency': emergency.get(cc, [{'number': '112', 'label': 'Emergency'}]),
        }

    doc = {
        'about': 'Generated by tool/build_regions.py. Do not edit by hand: '
        'change tool/regions/overrides.json and re-run.',
        'ranking': 'towers' if towers else 'codes',
        'sources': {
            'networks': {'url': MCCMNC_URL, 'sha256': sha(mccmnc), 'license': 'MIT'},
            'emergency': {'url': SHORT_URL, 'sha256': sha(short), 'license': 'Apache-2.0'},
            'emergency_labels': {'url': SOS_URL, 'sha256': sha(sos_tgz), 'license': 'MIT'},
            **(
                {'ranking': {'url': 'https://opencellid.org', 'license': 'CC-BY-SA-4.0'}}
                if towers
                else {}
            ),
        },
        'countries': countries,
    }
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(doc, ensure_ascii=False, indent=1) + '\n')
    print(
        f'{len(countries)} countries, '
        f'{sum(len(c["networks"]) for c in countries.values())} networks '
        f'-> {args.out}'
    )
    return 0


if __name__ == '__main__':
    sys.exit(main())

#!/usr/bin/env python3
r"""Counts cell towers per mobile network in an OpenCellID export, so
tool/build_regions.py can rank each country's networks by real coverage.

    python3 tool/count_towers.py cell_towers.csv.gz -o towers.csv

(On Windows: `python tool\count_towers.py cell_towers.csv.gz -o towers.csv`.
Use -o rather than `>`: PowerShell's `>` writes UTF-16.)

Get cell_towers.csv.gz from https://opencellid.org (Downloads, "full
database", needs your free account's token). The output is small (one line
per network code), so it goes in the repo. The export itself, and the token,
never do.

Only 4G and 5G cells seen since --since count: networks keep old 2G rows in
OpenCellID for years after they shut down.

OpenCellID data is CC BY-SA 4.0 (https://opencellid.org), so towers.csv is
too.
"""

from __future__ import annotations

import argparse
import csv
import gzip
import io
import sys
from collections import Counter
from datetime import datetime, timezone

# The full export's columns, for files that come without a header row.
COLUMNS = [
    'radio', 'mcc', 'net', 'area', 'cell', 'unit', 'lon', 'lat', 'range',
    'samples', 'changeable', 'created', 'updated', 'averageSignal',
]
MODERN = {'LTE', 'NR'}


def rows(path: str):
    raw = gzip.open(path, 'rt', newline='') if path.endswith('.gz') else open(
        path, newline=''
    )
    with raw as f:
        first = f.readline()
        header = next(csv.reader(io.StringIO(first)))
        if header and header[0].strip().lower() == 'radio':
            names = [h.strip() for h in header]
        else:
            names = COLUMNS
            f = _chain(first, f)
        for rec in csv.reader(f):
            yield dict(zip(names, rec))


def _chain(first: str, rest):
    yield first
    yield from rest


def count(path: str, since: int) -> Counter:
    towers: Counter = Counter()
    for rec in rows(path):
        if (rec.get('radio') or '').strip().upper() not in MODERN:
            continue
        try:
            mcc = int(rec['mcc'])
            mnc = int(rec.get('net') or rec.get('mnc') or '')
            updated = int(rec.get('updated') or 0)
        except ValueError:
            continue
        if updated < since:
            continue
        towers[(mcc, mnc)] += 1
    return towers


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('export', help='cell_towers.csv.gz from OpenCellID')
    ap.add_argument(
        '--since',
        default='2023-01-01',
        help='only cells seen on or after this date (default 2023-01-01)',
    )
    ap.add_argument('-o', '--out', help='write here (UTF-8) instead of stdout')
    args = ap.parse_args()
    since = int(
        datetime.fromisoformat(args.since).replace(tzinfo=timezone.utc).timestamp()
    )
    towers = count(args.export, since)
    f = open(args.out, 'w', encoding='utf-8', newline='') if args.out else sys.stdout
    with f:
        out = csv.writer(f, lineterminator='\n')
        out.writerow(['mcc', 'mnc', 'towers'])
        for (mcc, mnc), n in sorted(towers.items()):
            out.writerow([mcc, mnc, n])
    print(f'{len(towers)} network codes' + (f' -> {args.out}' if args.out else ''),
          file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())

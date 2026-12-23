"""Prepare local historical OpenCellID-style India cell estimates, never upload."""
import argparse
from collections import Counter
from datetime import datetime, timezone
import gzip
import json
from pathlib import Path

from import_opencellid import read, tower, inside

OUT = Path(__file__).resolve().parents[1] / 'data/india/cells'


def prepare(source, mcc):
    dest = OUT / f'{mcc}.csv.gz'
    temp = dest.with_suffix('.partial')
    counts = Counter()
    rejected = 0
    oldest, newest = float('inf'), 0
    with gzip.open(temp, 'wt', encoding='utf-8', compresslevel=4) as out:
        out.write('radio,mcc,mnc,lac,cid,long,lat,range,sample,created,updated,avgsignal\n')
        for r in read(str(source)):
            record = tower(r)
            if (not record or r['mcc'] != str(mcc) or
                    not inside(record, (68, 6, 98, 38))):
                rejected += 1
                continue
            counts[record['radio']] += 1
            updated = int(r['updated'])
            oldest = min(oldest, updated)
            newest = max(newest, updated)
            fields = [record['radio'], mcc, int(r['mnc']), record['area'], record['cell'],
                      float(r['long']), float(r['lat']), int(r['range'] or 0),
                      int(r['sample'] or 0), int(r['created']), updated, float(r['avgsignal'] or 0)]
            out.write(','.join(map(str, fields))+'\n')
    if not counts:
        raise ValueError('No India cells found')
    temp.replace(dest)
    dates = [datetime.fromtimestamp(t, timezone.utc).date().isoformat() for t in (oldest, newest)]
    return dict(file=dest.name, counts=counts, rejected=rejected, updated_dates=dates)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='Folder containing 404.csv and 405.csv')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    stats = [prepare(args.source / f'{m}.csv', m) for m in (404, 405)]
    report = json.dumps(stats, indent=2)
    (OUT/'inventory.json').write_text(report)
    print(report)

"""Resumable TRAI IDT India collector. See docs/signal-coverage.md."""
import argparse
import csv
from collections import defaultdict
from contextlib import closing
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import gzip
import json
import math
import os
from pathlib import Path
import shutil
import sqlite3
import time

from export_trai_idt import BASE, FAMILIES, coordinates, geohash

ROOT = Path(__file__).resolve().parents[1] / 'data/trai/india'
LAYERS = [f'{op}-coverage-{year}' for year in (2026, 2025) for op in FAMILIES]
MAX_Z = 15
METRICS = {'2G': 'rxlev', '3G': 'rscp', '4G': 'rsrp', '5G': 'ssRsrp'}
FIELDS = ['rxlev', 'rxqual', 'rxqul', 'rscp', 'ecio', 'rsrp', 'rsrq', 'sinr',
          'ssRsrp', 'ssRsrq', 'ssSinr', 'DL(Mbps)', 'UL (Mbps)']


def xyz(lat, lon, z):
    n = 1 << z
    return int((lon + 180) * n / 360), int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * n / 2)


def grid(z):
    left, top = xyz(38, 68, z)
    right, bottom = xyz(6, 98, z)
    for x in range(left, right + 1):
        for y in range(top, bottom + 1):
            yield x, y


def enqueue(db, tasks):
    db.executemany('insert or ignore into jobs(layer,z,x,y,priority) values(?,?,?,?,?)', tasks)


def initialize(db):
    db.executescript("""
        create table if not exists jobs(
            id integer primary key, layer text, z integer, x integer, y integer,
            priority integer, state text default 'todo', attempts integer default 0,
            error text, points integer default 0, payload blob,
            unique(layer,z,x,y));
        create index if not exists queue on jobs(priority,id) where state='todo';
        create index if not exists leaves on jobs(layer,id) where state='todo' and z=15;
        create index if not exists discovery on jobs(z,id) where state='todo' and z<15;
        create index if not exists buffer on jobs(id) where payload is not null;
        create table if not exists cooldown(until_ts real);
    """)
    with db:
        # Quick nationwide samples, then an independent grid so sparse areas get a chance.
        enqueue(db, ((k, 4, 11, 7, 0) for k in LAYERS))
        enqueue(db, ((k, 7, x, y, 5) for x, y in grid(7) for k in LAYERS))


def seed_land(db, land):
    """Cover every India survey tile, even when a parent returned no points."""
    if not land.is_file():
        return
    with closing(sqlite3.connect(land.as_uri()+'?mode=ro', uri=True)) as src:
        # Land inventory starts with one tile per state, then a shuffled grid.
        tiles = src.execute("select x,y from jobs where op='airtel' and tech='4G' order by id").fetchall()
    with db:
        db.execute('create table if not exists national_order(job integer primary key, rank integer)')
        db.execute('create index if not exists land_rank on national_order(rank)')
        tasks = [(k,10,x,y,3) for x,y in tiles for k in LAYERS]
        enqueue(db, tasks)
        db.executemany("""insert or ignore into national_order(job,rank)
            select id,? from jobs where layer=? and z=10 and x=? and y=? and state='todo'""",
            ((n,k,x,y) for n,(k,_,x,y,_) in enumerate(tasks)))


def decode(data, z, x, y):
    if not data:
        return []
    import mapbox_vector_tile
    if data.startswith(b'\x1f\x8b'):
        data = gzip.decompress(data)
    from google.protobuf.message import DecodeError
    try:
        groups = mapbox_vector_tile.decode(data, default_options={'y_coord_down': True})
    except DecodeError as exc:
        raise ValueError('Invalid vector tile') from exc
    if len(groups) != 1:
        raise ValueError('Unexpected tile layer count')
    group, = groups.values()
    size = group['extent']
    found = []
    for f in group['features']:
        if f['geometry']['type'] != 'Point':
            raise ValueError('Unexpected geometry')
        u, v = f['geometry']['coordinates']
        if 0 <= u < size and 0 <= v < size:
            lat, lon = coordinates(z, x, y, u, v, size)
            if 6 <= lat <= 38 and 68 <= lon <= 98:
                found.append((lat, lon, f['properties']))
    return found


def children(layer, z, x, y, pts):
    if not pts or z == MAX_Z:
        return
    if z == 4:
        # Bootstrap a real full-resolution tile for each operator and year.
        lat, lon, _ = pts[len(pts) // 2]
        yield layer, 11, *xyz(lat, lon, 11), 1
        return
    # Visit all four children even if the parent sample missed a quadrant.
    for dx in range(2):
        for dy in range(2):
            yield layer, z+1, 2*x+dx, 2*y+dy, 20-z
    # Fetch known occupied leaves early. The queue also explores their siblings.
    if z >= 10:
        seen = set()
        for lat, lon, _ in pts:
            xy = xyz(lat, lon, MAX_Z)
            if xy not in seen:
                yield layer, MAX_Z, *xy, 2 if not seen else 4
                seen.add(xy)
                if z == 10 and len(seen) == 2:
                    break  # Bound the fast sample. Deeper discovery still visits siblings.


def records(layer, z, x, y, pts):
    unique = set()
    for lat, lon, p in pts:
        stamp = (p.get('Date') or p.get('\ufeffDate') or '').strip(" '")
        label = p.get('Technology', '')
        values = {k: str(p[k]) if p.get(k) is not None else '' for k in FIELDS}
        key = (lat, lon, stamp, label, *values.values())
        if key in unique:
            continue
        unique.add(key)
        yield dict(cell=geohash(lat, lon), family=FAMILIES[layer[0]], lat=lat, lng=lon,
                   source_tile=f'{layer}/{z}/{x}/{y}.pbf', tech=label, measured_at_raw=stamp,
                   source_city=str(p.get('City', '')), source_lsa=str(p.get('LSA', '')), **values)


def complete(db, job, data):
    i, layer, z, x, y = job
    pts = decode(data, z, x, y)
    payload = None
    count = 0
    if z == MAX_Z and pts:
        rows = list(records(layer, z, x, y, pts))
        count = len(rows)
        payload = gzip.compress(json.dumps(rows).encode(), compresslevel=1)
    with db:
        enqueue(db, children(layer, z, x, y, pts))
        db.execute('update jobs set state=?,points=?,payload=?,error=null where id=?',
                   ('done' if pts else 'empty', count, payload, i))
    return count


def flush(db, root):
    import pyarrow as pa
    import pyarrow.parquet as pq
    batch = db.execute('select id,payload from jobs where payload is not null order by id limit 24').fetchall()
    if not batch:
        return
    rows = [r for _, blob in batch for r in json.loads(gzip.decompress(blob))]
    dest = root / 'points' / f'part-{batch[0][0]}-{batch[-1][0]}.parquet'
    temp = dest.with_suffix('.partial')
    pq.write_table(pa.Table.from_pylist(rows), temp, compression='zstd')
    if pq.read_metadata(temp).num_rows != len(rows):
        raise ValueError('Parquet validation failed')
    os.replace(temp, dest)
    with db:
        db.executemany('update jobs set payload=null where id=?', [(i,) for i, _ in batch])


def status(db):
    for row in db.execute("""select layer, sum(state='todo'),sum(state='empty'),
        sum(state='done'),sum(state='failed'),sum(points) from jobs group by layer"""):
        print('%s queued=%s empty=%s populated=%s failed=%s z15_points=%s' % row)
    print('Buffered points:', db.execute('select coalesce(sum(points),0) from jobs where payload is not null').fetchone()[0])
    print('Recent errors:', db.execute('select error from jobs where error is not null limit 3').fetchall())


def backoff(attempts, header):
    delay = min(3600, 30 * 2 ** min(attempts, 7))
    if header:
        try:
            delay = max(delay, int(header))
        except ValueError:
            try:
                delay = max(delay, parsedate_to_datetime(header).timestamp() - time.time())
            except (ValueError, TypeError, OverflowError):
                pass
    return delay


def state_filter(boundary):
    """Index pending state tiles for this connection only, including future children."""
    import shapely as sh
    from functools import lru_cache

    shape = sh.from_geojson(boundary.read_bytes())
    sh.prepare(shape)
    west, south, east, north = shape.bounds
    left, top = xyz(north, west, 10)
    right, bottom = xyz(south, east, 10)

    @lru_cache(maxsize=32768)
    def intersects(z, x, y):
        if z < 10:
            return False
        shift = z - 10
        if not (left <= x >> shift <= right and top <= y >> shift <= bottom):
            return False
        n = 1 << z
        def latitude(row):
            return math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * row / n))))
        return bool(sh.intersects(shape, sh.box(x*360/n-180, latitude(y+1),
                                                (x+1)*360/n-180, latitude(y))))

    return intersects


def prioritize_state(db, boundary):
    db.create_function('in_state', 3, state_filter(boundary))
    db.executescript("""
        create temp table state_queue(job integer primary key, zoom integer);
        create index temp.state_zoom on state_queue(zoom,job);
        insert into state_queue select id,z from jobs
            where state='todo' and in_state(z,x,y);
        create temp trigger state_added after insert on main.jobs
            when new.state='todo' and in_state(new.z,new.x,new.y)
            begin insert into state_queue values(new.id,new.z); end;
        create temp trigger state_checked after update of state on main.jobs
            when new.state!='todo'
            begin delete from state_queue where job=new.id; end;
    """)
    print('Telangana priority, pending checks:', db.execute(
        'select count(*) from state_queue').fetchone()[0], flush=True)


def state_job(db):
    # Finish discovery first so the remaining fine-grained work becomes visible.
    return db.execute("""select id,layer,z,x,y from jobs where id=(
        select job from state_queue order by zoom,job limit 1)""").fetchone()


def next_job(db, step):
    query = "select id,layer,z,x,y from jobs where state='todo' "
    if step % 5 == 0 and db.execute("select 1 from sqlite_master where name='national_order'").fetchone():
        # Sweep the shuffled national grid alongside deeper tile discovery.
        job = db.execute("""select id,layer,z,x,y from national_order cross join jobs
            on id=job where state='todo' order by rank limit 1""").fetchone()
        if job:
            return job
    # Interleave national discovery with operator/year rounds at full resolution.
    if step % 5 == 4:
        job = db.execute(query + "and z<15 order by z,id limit 1").fetchone()
    else:
        layer = LAYERS[(step - step // 5) % len(LAYERS)]
        job = db.execute(query + "and z=15 and layer=? order by id limit 1", (layer,)).fetchone()
    return job or db.execute(query + "order by id limit 1").fetchone()


def run(db, root, limit):
    import requests
    session = requests.Session()
    session.headers['User-Agent'] = 'SignalSafe-IDT/1.0 (research; single worker)'
    flush(db, root)
    boundary = root / 'telangana.geojson'
    focused = boundary.is_file()
    if focused:
        prioritize_state(db, boundary)
    streak = 0
    for step in range(limit or 10**9):
        if (root / 'pause').exists() or shutil.disk_usage(root).free < 5 * 1024**3:
            print('Paused by flag or low disk space')
            break
        until = db.execute('select max(until_ts) from cooldown').fetchone()[0] or 0
        if until > time.time():
            time.sleep(min(30, until - time.time()))
            continue
        job = state_job(db) if focused else None
        if focused and job is None:
            flush(db, root)
            print('Telangana queue drained. Continuing nationwide.', flush=True)
            focused = False
        if job is None:
            job = next_job(db, step)
        if not job:
            break
        i, layer, z, x, y = job
        url = f'{BASE}/{layer}/{z}/{x}/{y}.pbf'
        response = None
        try:
            response = session.get(url, timeout=(10, 45), allow_redirects=False)
            if response.status_code not in (200, 204):
                raise ValueError(f'HTTP {response.status_code}')
            if response.status_code == 200 and not response.content:
                raise ValueError('Unexpected empty 200')
            n = complete(db, job, response.content)
            streak = 0
        except (requests.RequestException, ValueError, KeyError, OSError) as exc:
            streak += 1
            attempts = db.execute('select attempts from jobs where id=?', (i,)).fetchone()[0]
            code = response.status_code if response is not None else 0
            delay = backoff(max(attempts, streak-1), response.headers.get('Retry-After') if response is not None else None)
            with db:
                db.execute('delete from cooldown')
                db.execute('insert into cooldown values (?)', (time.time()+delay,))
                db.execute('update jobs set attempts=attempts+1,error=?,state=? where id=?',
                           (str(exc)[:300], 'failed' if attempts >= 3 else 'todo', i))
            print(datetime.now(timezone.utc), url, exc, 'delay', delay, flush=True)
            if code in (401, 403) or streak >= 6:
                break
            continue
        buffered = db.execute('select count(*),sum(points) from jobs where payload is not null').fetchone()
        if buffered[0] >= 24 or (buffered[1] or 0) >= 50000 or step in (16, 24) or step % 120 == 119:
            flush(db, root)
        if n or step % 100 == 0:
            print(datetime.now(timezone.utc), layer, z, x, y, n, flush=True)
        time.sleep(1)
    flush(db, root)
    status(db)


def score(row):
    # Count a multi-radio point once, averaging its valid radio scores.
    scores = []
    for tech, field in METRICS.items():
        try:
            value = float(row[field])
        except (ValueError, TypeError):
            continue
        if -150 <= value <= -30:
            adjusted = round(value) - (10 if tech in ('2G', '3G') else 0)
            scores.append(max(0, min(1, (adjusted + 120) / 35)))
    return sum(scores) / len(scores) if scores else None


def snapshot(root):
    import pyarrow.parquet as pq
    totals = defaultdict(lambda: [0.0, 0])
    paths = sorted((root / 'points').glob('*.parquet'))
    for path in paths:
        columns = ['cell', 'family', *METRICS.values()]
        for row in pq.read_table(path, columns=columns).to_pylist():
            value = score(row)
            if value is not None:
                bucket = totals[row['cell'], row['family']]
                bucket[0] += value
                bucket[1] += 1
    if not totals:
        raise ValueError('No usable measurements published yet')
    dest = root / 'india_coverage_cells.csv'
    temp = dest.with_suffix('.partial')
    with temp.open('w', newline='', encoding='utf-8') as out:
        writer = csv.writer(out)
        writer.writerow(['cell','family','score','confidence','towers_n','reports_n','samples_n'])
        for (cell, family), (total, n) in sorted(totals.items()):
            writer.writerow([cell, family, round(total/n, 7), round(1-1/(1+min(20,n)*.5),7), 0, 0, n])
    os.replace(temp, dest)
    print(dest, len(totals), 'cell/family rows from', len(paths), 'parts')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['run', 'status', 'pause', 'retry', 'snapshot'])
    parser.add_argument('--limit', type=int, default=0)
    args = parser.parse_args()
    ROOT.mkdir(parents=True, exist_ok=True)
    if args.command == 'snapshot':
        snapshot(ROOT)
        return
    if args.command == 'pause':
        (ROOT / 'pause').touch()
        return
    if args.command == 'status':
        with sqlite3.connect((ROOT / 'queue.sqlite').as_uri() + '?mode=ro', uri=True) as db:
            status(db)
        return
    import msvcrt
    with (ROOT / 'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        (ROOT / 'points').mkdir(exist_ok=True)
        (ROOT / 'pause').unlink(missing_ok=True)
        with sqlite3.connect(ROOT / 'queue.sqlite') as db:
            initialize(db)
            seed_land(db, ROOT.parents[1]/'india/operator_india/land.sqlite')
            if args.command == 'retry':
                with db:
                    db.execute("update jobs set state='todo', attempts=0 where state='failed'")
            run(db, ROOT, args.limit)


if __name__ == '__main__':
    main()

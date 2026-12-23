"""Durable side queue for one-kilometre corridors and separate H3 context."""
import json
import math
import sqlite3
import time
import traceback
from itertools import zip_longest

import h3
import mapbox_vector_tile
import requests
from route_pilot import route, xyz
from study import BASE, catalog, folder, write
from trai_udt import FAMILIES, URL, decode

ROOT = BASE/'v3'


def corridor(key, study):
    dest = folder(key)/'v3/plan.json'
    if dest.exists():
        return json.loads(dest.read_bytes())
    _,ys,xs = route(.05,folder(key))
    tiles = set(map(tuple,study['tiles']))
    # Bounding squares conservatively cover the disk between adjacent 50 m samples.
    for y,x in zip(ys,xs):
        dy = 1.04/110
        dx = 1.04/(110*math.cos(math.radians(y+dy)))
        left,top = xyz(y+dy,x-dx,15)
        right,bottom = xyz(y-dy,x+dx,15)
        tiles.update((a,b) for a in range(left,right+1) for b in range(top,bottom+1))
    plan = {'regional': sorted({(x>>3,y>>3) for x,y in tiles}),
            'extra':sorted(tiles-set(map(tuple,study['tiles'])))}
    write(dest,plan)
    return plan


def regional(blob,op):
    if not blob:
        return
    for feature in mapbox_vector_tile.decode(blob)[f'{op}_coverage']['features']:
        p = feature['properties']
        cell = p['h3']
        res = h3.get_resolution(cell)
        if res not in (6,7,8) or str(p['o'])!=op:
            continue
        for tech in ('4G','5G'):
            n = p.get('c_'+tech,0)
            value = p.get('sig_'+tech+'_p50')
            if n and value is not None and -150<=value<=-30:
                yield FAMILIES[op],cell,res,tech,n,value


def schedule(plans,done):
    queues = []
    for plan in plans:
        coarse,fine = [[(z,op,x,y) for x,y in plan[k] for op in FAMILIES
                         if (z,op,x,y) not in done] for k,z in [('regional',12),('extra',15)]]
        queue = []
        for i in range(0,max(len(coarse),len(fine)),4):
            queue.extend(coarse[i:i+4])
            queue.extend(fine[i:i+4])
        queues.append(queue)
    return list(dict.fromkeys(job for batch in zip_longest(*queues) for job in batch if job))


def work():
    db = sqlite3.connect(BASE/'udt/coverage.sqlite',timeout=30)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS regional(family TEXT,h3 TEXT,res INTEGER,tech TEXT,n INTEGER,
            p50 REAL,PRIMARY KEY(family,h3,tech));
        CREATE TABLE IF NOT EXISTS regional_tiles(op TEXT,x INTEGER,y INTEGER,
            fetched TEXT DEFAULT CURRENT_TIMESTAMP,PRIMARY KEY(op,x,y));
    """)
    if not db.execute("select 1 from sqlite_master where name='cells'").fetchone():
        raise RuntimeError('Waiting for base UDT collector')
    client = requests.Session()
    client.headers['User-Agent'] = 'SignalSafe local route research/3.0'
    while not (ROOT/'stop').exists():
        plans = [corridor(k,v) for k,v in catalog()[0].items() if v.get('endpoints')
                 and not (folder(k)/'v3/stop').exists()]
        done = set(db.execute('SELECT 15,op,x,y FROM tiles UNION ALL SELECT 12,op,x,y FROM regional_tiles'))
        jobs = schedule(plans,done)
        write(ROOT/'collector.json',dict(at=time.time(),pending=len(jobs),phase='Collecting' if jobs else 'Watching'))
        if not jobs:
            time.sleep(60)
        for z,op,x,y in jobs[:40]:
            if (ROOT/'stop').exists():
                return
            time.sleep(2.5)
            r = client.get(f'{URL}/{op}-coverage/{z}/{x}/{y}.pbf',timeout=35)
            r.raise_for_status()
            if r.status_code!=204 and (r.status_code!=200 or not r.content):
                raise ValueError('Unexpected tile response')
            with db:
                if z==12:
                    db.executemany('INSERT OR IGNORE INTO regional VALUES(?,?,?,?,?,?)',regional(r.content,op))
                    db.execute('INSERT OR IGNORE INTO regional_tiles(op,x,y) VALUES(?,?,?)',(op,x,y))
                else:
                    db.executemany('INSERT OR IGNORE INTO cells VALUES(?,?,?,?,?,?,?,?)',decode(r.content,op))
                    db.execute('INSERT OR IGNORE INTO tiles(op,x,y) VALUES(?,?,?)',(op,x,y))


if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'collector.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'stop').exists():
            try:
                work()
            except Exception as exc:
                traceback.print_exc()
                status = getattr(getattr(exc,'response',None),'status_code',None)
                write(ROOT/'collector.json',dict(at=time.time(),phase='Retry pending',code=status))
                if status in (401,403):
                    break
                time.sleep(1800 if status==429 else 120)

"""Resumable User Data Tests coverage for registered route tiles."""
import sqlite3
import time
from itertools import zip_longest

import h3
import mapbox_vector_tile
import requests
from study import BASE, catalog
from export_trai_idt import FAMILIES

ROOT = BASE/'udt'
URL = 'https://tiles.trai.gov.in/myspeed/hex/data'


def decode(blob, op, fine_only=False):
    if not blob:
        return
    layer = mapbox_vector_tile.decode(blob)[f'{op}_coverage']
    for feature in layer['features']:
        p = feature['properties']
        if not p['minzoom'] <= 15 <= p['maxzoom']:
            continue
        cell = p['h3']
        if fine_only and h3.get_resolution(cell)!=10:
            continue
        if str(p['o']) != op or h3.get_resolution(cell) != 10:
            raise ValueError('Unexpected operator or H3 resolution')
        lat, lng = h3.cell_to_latlng(cell)
        for tech in ('2G','3G','4G','5G','NR_NSA','NR_SA'):
            count = p.get('c_'+tech, 0)
            if count > 0:
                yield (FAMILIES[op], cell, tech, lat, lng, count,
                       p.get('sig_'+tech), p.get(f'sig_{tech}_p50'))


def main():
    ROOT.mkdir(parents=True,exist_ok=True)
    db = sqlite3.connect(ROOT/'coverage.sqlite')
    db.executescript("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS cells(family TEXT,h3 TEXT,tech TEXT,
          center_lat REAL,center_lng REAL,n INTEGER,signal REAL,p50 REAL,
          PRIMARY KEY(family,h3,tech));
        CREATE TABLE IF NOT EXISTS tiles(op TEXT,x INTEGER,y INTEGER,
          fetched TEXT DEFAULT CURRENT_TIMESTAMP,PRIMARY KEY(op,x,y));
    """)
    session = requests.Session()
    session.headers['User-Agent'] = 'SignalSafe route research/1.0'
    routes = [s['tiles'] for s in catalog()[0].values() if s.get('endpoints')]
    jobs = list(dict.fromkeys((op,*tile) for batch in zip_longest(*routes)
                              for tile in batch if tile for op in FAMILIES))
    done = set(db.execute('SELECT op,x,y FROM tiles'))
    print('planned',len(jobs),'cached',len(done.intersection(jobs)))
    for i,(op,x,y) in enumerate(jobs,1):
        if (op,x,y) in done:
            continue
        for attempt in range(6):
            time.sleep(1.5)
            try:
                r = session.get(f'{URL}/{op}-coverage/15/{x}/{y}.pbf',timeout=30)
                if r.status_code in (403,401,429):
                    r.raise_for_status()
                if r.status_code == 204 or (r.status_code == 200 and r.content):
                    break
                r.raise_for_status()
                raise ValueError('Unexpected empty response')
            except requests.RequestException as exc:
                if attempt == 5 or (exc.response is not None and exc.response.status_code in (401,403,429)):
                    raise
                print(i,exc)
                time.sleep(10*2**attempt)
        with db:
            db.executemany('INSERT OR IGNORE INTO cells VALUES(?,?,?,?,?,?,?,?)',
                           decode(r.content,op))
            db.execute('INSERT OR IGNORE INTO tiles(op,x,y) VALUES(?,?,?)',(op,x,y))
        if i%10 == 0 or i == len(jobs):
            print(i,len(jobs),db.execute('SELECT count(*) FROM cells').fetchone()[0])


if __name__ == '__main__':
    main()

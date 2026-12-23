"""Resumable India operator overlay cache. No map classifications become observations."""
import json
import random
import sqlite3
import time

import numpy as np
import requests
import shapely as sh

from operator_maps import CACHE, STATES, Z, check_geo, image, pixels, raster_url
from study import BASE,write

ROOT = BASE/'operator_india'
DB = ROOT/'land.sqlite'
OPS = ['airtel','jio','vi']
REGIONS = sorted(set(STATES.values())|{'chennai','kolkata'})


def footprint():
    path = CACHE/'india_land.json'
    if not path.exists():
        meta = requests.get('https://www.geoboundaries.org/api/current/gbOpen/IND/ADM0/',timeout=30)
        meta.raise_for_status()
        info = meta.json()
        r = requests.get(info['simplifiedGeometryGeoJSON'],timeout=60)
        r.raise_for_status()
        write(CACHE/'india_land_source.json',info)
        write(path,r.json())
    shape = sh.from_geojson(path.read_bytes())
    if not 250<shape.area<340:
        raise ValueError('Unexpected India land boundary')
    sh.prepare(shape)
    n = 1<<Z
    w,s,e,b = shape.bounds
    (left,top),(right,bottom) = pixels(np.array([[b,w],[s,e]]))//256
    xs = np.arange(left,right+2)*360/n-180
    ys = np.degrees(np.arctan(np.sinh(np.pi*(1-2*np.arange(top,bottom+2)/n))))
    tiles = set()
    for j in range(len(ys)-1):
        boxes = sh.box(xs[:-1],ys[j+1],xs[1:],ys[j])
        tiles.update((int(left+i),int(top+j)) for i in np.flatnonzero(sh.intersects(shape,boxes)))
    # Include islands and named Indian settlements outside the simplified footprint.
    with sqlite3.connect((BASE/'places.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        places = db.execute('SELECT lat,lon,state FROM places ORDER BY pop DESC').fetchall()
    codes = {}
    for (_,_,state),tile in zip(places,(pixels(np.array([r[:2] for r in places]))//256).tolist()):
        tiles.add(tuple(tile))
        codes.setdefault(state,tuple(tile))
    first = list(dict.fromkeys(codes.values()))
    rest = sorted(tiles-set(first))
    random.Random(42).shuffle(rest)
    return first+rest


def initialize(db):
    db.executescript("""
      PRAGMA journal_mode=WAL;
      CREATE TABLE IF NOT EXISTS jobs(id INTEGER PRIMARY KEY,op TEXT,tech TEXT,x INTEGER,y INTEGER,
        name TEXT UNIQUE,state TEXT DEFAULT 'pending',attempts INTEGER DEFAULT 0,
        until_ts REAL DEFAULT 0,detail TEXT,updated REAL,painted INTEGER,known INTEGER);
      CREATE INDEX IF NOT EXISTS waiting ON jobs(state,id);
      CREATE TABLE IF NOT EXISTS cooldown(op TEXT PRIMARY KEY,until_ts REAL);
    """)
    if db.execute('SELECT count(*) FROM jobs').fetchone()[0]:
        return
    tasks = []
    for i,(x,y) in enumerate(footprint()):
        if i<len(REGIONS):
            tasks.append(('bsnl','4G',None,None,REGIONS[i]+'_4g.geojson'))
        for t in ['4G','5G']:
            for op in OPS:
                tasks.append((op,t,x,y,f'{op}_pilot_{t}_{Z}_{x}_{y}.png'))
    with db:
        db.executemany('INSERT INTO jobs(op,tech,x,y,name) VALUES(?,?,?,?,?)',tasks)
    print('Planned',len(tasks),flush=True)


def ingest(session,op,t,x,y,name):
    from operator_maps import classify
    if op=='bsnl':
        url = 'https://bsnl.co.in/geojson/'+name
    else:
        vi = {}
        if op=='vi':
            meta = ROOT/'vi.json'
            if not meta.exists():
                r = session.post('https://www.myvi.in/vicoverage/api/engine/rest/v1/rpc/get_technology_tile_map',
                                 json={},timeout=25)
                r.raise_for_status()
                vi = r.json()
                for tech in ['4G','5G']:
                    raster_url('vi',tech,x,y,vi)
                write(meta,vi)
            vi = json.loads(meta.read_bytes())
            name = name.replace('_pilot_', '_'+vi[t.lower()]['tile_url'].split('/')[-2]+'_')
        url = raster_url(op,t,x,y,vi)
    path = CACHE/name
    if path.exists():
        blob = path.read_bytes()
    else:
        r = session.get(url,timeout=60)
        r.raise_for_status()
        if r.status_code==204:
            return name,'unavailable',None,None
        blob = r.content
    painted = known = None
    state = 'cached'
    if op=='bsnl':
        try:
            check_geo(blob)
        except (KeyError,TypeError,ValueError):
            if not json.loads(blob).get('features'):
                raise ValueError('Missing BSNL polygons')
            state = 'review'
            path = ROOT/name
    else:
        px = classify(op,t,image(blob).reshape(-1,4))
        painted,known = int((px==1).sum()),int(np.isfinite(px).sum())
    if not path.exists():
        tmp = path.with_suffix('.national-part')
        tmp.write_bytes(blob)
        tmp.replace(path)
    return name,state,painted,known


def work():
    CACHE.mkdir(exist_ok=True)
    db = sqlite3.connect(DB,timeout=30)
    initialize(db)
    session = requests.Session()
    session.headers['User-Agent'] = 'SignalSafe local coverage comparison/1.0'
    while not (ROOT/'pause').exists():
        now = time.time()
        job = db.execute("""SELECT id,op,tech,x,y,name,attempts FROM jobs WHERE state='pending'
           AND until_ts<=? AND op NOT IN (SELECT op FROM cooldown WHERE until_ts>?) ORDER BY id LIMIT 1""",
           (now,now)).fetchone()
        if not job:
            if db.execute("SELECT count(*) FROM jobs WHERE state='pending'").fetchone()[0]==0:
                (ROOT/'complete').touch()
                return
            time.sleep(30)
            continue
        i,op,t,x,y,name,attempts = job
        until,detail,painted,known = 0,None,None,None
        try:
            name,state,painted,known = ingest(session,op,t,x,y,name)
        except (requests.RequestException,ValueError,OSError,KeyError,TypeError) as exc:
            response = getattr(exc,'response',None)
            code = getattr(response,'status_code',None)
            detail = str(code or type(exc).__name__)
            state = 'pending' if attempts<3 else 'failed'
            until = time.time()+min(3600,120*2**attempts)
            if code in (404,410):
                state = 'unavailable'
            if code in (401,403):
                state = 'blocked'
                db.execute("UPDATE jobs SET state='blocked',detail=? WHERE state='pending' AND op=?",(detail,op))
            if code==429 or (code and code>=500):
                retry = response.headers.get('Retry-After','')
                until = time.time()+max(1800 if code==429 else 120,int(retry) if retry.isdigit() else 0)
                db.execute('INSERT OR REPLACE INTO cooldown VALUES(?,?)',(op,until))
            print(i,op,t,detail,state,flush=True)
        with db:
            db.execute("""UPDATE jobs SET state=?,name=?,attempts=attempts+1,until_ts=?,detail=?,
                updated=?,painted=?,known=? WHERE id=?""",(state,name,until,detail,time.time(),painted,known,i))
        time.sleep(.1 if (CACHE/name).exists() and time.time()-(CACHE/name).stat().st_mtime>30 else 3)


if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        work()

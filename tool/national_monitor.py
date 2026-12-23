"""Geographic inventory and repeatable Flutter replay, independent of selected studies."""
from collections import Counter
import gzip
import hashlib
import json
from contextlib import closing
import shutil
import sqlite3
import struct
import subprocess
import time
import traceback
import numpy as np
from india_roads import ROOT, REPO, build
from india_elevation import ROOT as DEM
from operator_maps import pixels
from study import BASE, write
from v4_data import read

OPS = ('airtel','bsnl','jio','vi')
ASSETS = REPO/'assets/history'

def query(path, sql):
    with closing(sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=10)) as db:
        return db.execute(sql).fetchall()

def inventory():
    rows = {}
    for x,y,done in query(BASE/'operator_india/land.sqlite',
            "select x,y,sum(state='cached') from jobs where x is not null group by x,y"):
        rows[x*1024+y] = dict(x=x,y=y,maps=done,drive=[0]*4,user=[0]*4,forecast=[0]*4,
                              towers=0,checked=0,survey=0)
    for path,sql,field in [
        (BASE/'v4/udt.sqlite','select x,y,sum(done) from jobs group by x,y','survey'),
        (BASE.parent/'trai/india/queue.sqlite',
         "select x,y,count(*) from jobs where z=10 and state in ('done','empty') group by x,y",'checked')]:
        for x,y,count in query(path,sql):
            if x*1024+y in rows: rows[x*1024+y][field]=count
    def tiles(ll):
        x,y=(pixels(ll)//256).T
        return x*1024+y
    tower=json.loads((REPO/'assets/map/india-towers.json').read_bytes())['sites']
    for key,n in Counter(tiles(np.array([p[:2] for p in tower]))).items():
        if key in rows: rows[key]['towers']=n
    raw=(ASSETS/'india.bin').read_bytes()
    keys=np.frombuffer(raw,offset=4,dtype=[('key','<u4'),('rest','V12')])['key']
    cells=np.unique(keys//2)
    grid=cells//4
    coords=np.c_[(grid//16000+.5)/444,(grid%16000+28000.5)/424]
    for key,n in Counter(tiles(coords)*4+cells%4).items():
        if key//4 in rows: rows[key//4]['drive'][key%4]=n
    raw=(ASSETS/'evidence.bin').read_bytes()
    for i in range(struct.unpack_from('>I',raw,12)[0]):
        key,start,size=struct.unpack_from('>III',raw,16+i*12)
        if key not in rows: continue
        flags=np.frombuffer(gzip.decompress(raw[start:start+size]),dtype='uint8')[65544::9]
        counts=np.bincount(flags[flags<32]>>2,minlength=8)
        rows[key]['user']=counts[:4].tolist()
        rows[key]['forecast']=counts[4:].tolist()
    for r in rows.values():
        lon=(r['x']+.5)*360/1024-180
        lat=np.degrees(np.arctan(np.sinh(np.pi*(1-2*(r['y']+.5)/1024))))
        r['terrain']=(DEM/f'Copernicus_DSM_COG_10_N{int(lat):02}_00_E{int(lon):03}_00_DEM.tif').exists()
    write(ROOT/'tiles.json',list(rows.values()))
    by_op={}
    for i,op in enumerate(OPS):
        by_op[op]=dict(measured=sum(bool(r['drive'][i]+r['user'][i]) for r in rows.values()),
                       forecast=sum(bool(r['forecast'][i]) for r in rows.values()))
    write(ROOT/'inventory.json',dict(at=time.time(),tiles=len(rows),operators=by_op,
        towers=sum(bool(r['towers']) for r in rows.values()),terrain=sum(r['terrain'] for r in rows.values()),
        checked=sum(r['checked'] for r in rows.values()),survey=sum(r['survey'] for r in rows.values())))

def revision():
    sha=hashlib.sha256()
    for path in [ASSETS/'india.bin',ASSETS/'evidence.bin',ROOT/'roads.json',
                 REPO/'tool/national_replay_test.dart', REPO/'lib/features/map/live_routes.dart',
                 *sorted((REPO/'lib/signal').glob('*.dart'))]:
        sha.update(path.read_bytes())
    return sha.hexdigest()

def summarize(rows):
    result={}
    for kind in ('all','highway','regional','local'):
        sample=[r for r in rows if kind=='all' or r['kind']==kind]
        if not sample: continue
        result[kind]=dict(count=len(sample))
        for op in ('all',*OPS):
            parts=np.asarray([r[op] for r in sample])
            result[kind][op]=dict(metres=parts.sum(axis=0).tolist(),
                 blank=int((parts[:,:2].sum(axis=1)==0).sum()))
    return result

def refresh_preview(sig):
    dest=REPO/'build/route_preview/assets/assets/history'
    if not dest.is_dir(): return False
    payload={name:(ASSETS/name).read_bytes() for name in ('india.bin','evidence.bin','version.txt')}
    if revision()!=sig: raise RuntimeError('Package changed before preview update')
    for name,raw in payload.items():
        path=dest/name
        if path.exists() and path.read_bytes()==raw: continue
        tmp=path.with_suffix('.next')
        tmp.write_bytes(raw)
        tmp.replace(path)
    return True

def replay():
    sig=revision()
    previous=read(ROOT/'current.json')
    if previous.get('revision')==sig and (ROOT/'results.json').exists():
        refresh_preview(sig)
        return
    write(ROOT/'status.json',dict(phase='Testing offline roads',at=time.time()))
    temp=ROOT/'replay.tmp'
    temp.unlink(missing_ok=True)
    with (ROOT/'flutter.log').open('wb') as log:
        subprocess.run([shutil.which('flutter'),'test','--no-pub','tool/national_replay_test.dart','-r','expanded'],
            cwd=REPO,stdout=log,stderr=subprocess.STDOUT,timeout=900,check=True,
            creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    if revision()!=sig: raise RuntimeError('Package changed during replay')
    rows=read(temp)
    summary=summarize(rows)
    temp.replace(ROOT/'results.json')
    write(ROOT/'current.json',dict(at=time.time(),revision=sig,groups=summary,
        previous=previous.get('groups') if previous.get('sample')==read(ROOT/'roads.json')['version'] else None,
        sample=read(ROOT/'roads.json')['version'],preview=refresh_preview(sig)))

def watch():
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'monitor.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'stop').exists():
            try:
                inventory()
                build()
                for attempt in range(3):
                    try:
                        replay()
                        break
                    except RuntimeError:
                        if attempt==2: raise
                write(ROOT/'status.json',dict(phase='Watching',at=time.time()))
            except Exception as exc:
                traceback.print_exc()
                write(ROOT/'status.json',dict(phase='Retry pending',error=str(exc)[:150],at=time.time()))
            for _ in range(60):
                if (ROOT/'stop').exists(): return
                time.sleep(5)

if __name__=='__main__':
    watch()

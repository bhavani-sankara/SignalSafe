"""Match cached national raster classifications to available same-layer IDT medians."""
import sqlite3
import time
import traceback

import numpy as np
import pandas as pd
import pyarrow.parquet as pq

from india_operator_maps import DB, ROOT, CACHE, OPS
from operator_maps import classify, compare, pixels, image
from study import BASE,write


def validate():
    with sqlite3.connect(DB.as_uri()+'?mode=ro',uri=True) as db:
        tiles = {(op,t,x,y):path for op,t,x,y,path in db.execute(
            "SELECT op,tech,x,y,name FROM jobs WHERE state='cached' AND op!='bsnl'")}
    wanted = {op:{x*1024+y for f,t,x,y in tiles if f==op} for op in OPS}
    parts = []
    files = sorted((BASE.parent/'trai/india/points').glob('*.parquet'))
    for path in files:
        points = pq.read_table(path,columns=['family','lat','lng','rsrp','ssRsrp']).to_pandas()
        xy = pixels(points[['lat','lng']].to_numpy())//256
        tile = xy[:,0]*1024+xy[:,1]
        mask = np.zeros(len(points),bool)
        for op in OPS:
            mask |= (points.family.to_numpy()==op)&np.isin(tile,list(wanted[op]))
        if mask.any():
            parts.append(points.loc[mask])
    scores = {}
    if parts:
        data = pd.concat(parts,ignore_index=True)
        data['a'] = np.floor(data.lat*444)
        data['b'] = np.floor(data.lng*424)
        for t,col in [('4G','rsrp'),('5G','ssRsrp')]:
            data['dbm'] = pd.to_numeric(data[col],errors='coerce')
            bins = data[data.dbm.between(-150,-30)].groupby(['family','a','b'])[['lat','lng','dbm']].median().reset_index()
            for op,frame in bins.groupby('family'):
                px = pixels(frame[['lat','lng']].to_numpy())
                frame = frame.reset_index(drop=True)
                values = np.full(len(px),np.nan)
                for (x,y),idx in frame.groupby([px[:,0]//256,px[:,1]//256]).groups.items():
                    path = tiles.get((op,t,x,y))
                    if path:
                        u,v = (px[idx]%256).T
                        values[idx] = classify(op,t,image((CACHE/path).read_bytes())[v,u])
                scores[op+' '+t] = compare(values,frame.dbm.to_numpy())
    write(ROOT/'validation.json',dict(at=time.time(),tiles=len(tiles),files=len(files),scores=scores))
    print(len(tiles),len(files),sum(s['tested'] for s in scores.values()),flush=True)


if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'validation.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'pause').exists():
            try:
                validate()
            except Exception:
                traceback.print_exc()
            for _ in range(120):
                if (ROOT/'pause').exists():
                    break
                time.sleep(5)

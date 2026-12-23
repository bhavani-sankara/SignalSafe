"""Independent map audit. No model predictions or training outputs are inputs."""
import json
import sqlite3
import time
import traceback

import numpy as np
import pandas as pd
import pyarrow.parquet as pq
from scipy.spatial import cKDTree
from india_operator_maps import DB, ROOT, CACHE
from operator_maps import STATES, compare, classify, pixels, image, polygon_mask
from study import BASE, write

KEY = ['a','b','family','tech']
SCALE = np.array([111.,106.])
LIMIT = -110
MIN_TIMES = 3


def observations(files):
    # Published batches are immutable. Cache compact, timestamped observations.
    cache = ROOT/'observations'
    cache.mkdir(exist_ok=True)
    paths = []
    for path in files:
        dest = cache/path.name
        if not dest.exists():
            d = pq.read_table(path,columns=['lat','lng','family','tech','rsrp','ssRsrp','measured_at_raw']).to_pandas()
            d = d.loc[d.tech.isin(['4G','5G'])].copy()
            d['dbm'] = pd.to_numeric(d.rsrp.where(d.tech=='4G',d.ssRsrp),errors='coerce')
            d['stamp'] = pd.to_datetime(d.measured_at_raw.str.strip(),format='%d-%m-%Y %H:%M:%S',errors='coerce')
            d = d.loc[d.dbm.between(-150,-30)&d.stamp.notna(),['family','tech','lat','lng','stamp','dbm']]
            d[['a','b']] = np.floor(d[['lat','lng']].to_numpy()*SCALE*4).astype('int32')
            tmp = dest.with_suffix('.part')
            d.to_parquet(tmp,index=False,engine='pyarrow')
            tmp.replace(dest)
        paths.append(dest)
    return pq.read_table(paths).to_pandas()


def summarize(raw):
    raw = raw.drop_duplicates(KEY+['stamp','lat','lng','dbm'])
    raw['day'] = raw.stamp.dt.normalize()
    daily = raw.groupby(KEY+['day'],as_index=False).agg(
        lat=('lat','median'),lng=('lng','median'),dbm=('dbm','median'),times=('stamp','nunique'))
    daily['weak'] = (daily.dbm<LIMIT)&(daily.times>=MIN_TIMES)
    daily['strong'] = daily.dbm>=LIMIT
    bins = daily.groupby(KEY,as_index=False).agg(lat=('lat','median'),lng=('lng','median'),
        dbm=('dbm','median'),times=('times','sum'),days=('day','size'),weak_days=('weak','sum'),
        strong_days=('strong','sum'),last=('day','max'))
    # Require distinct carriers on the same day. A stronger observed layer
    # makes this a mixed location, not a multi-operator outage.
    group = ['a','b','day']
    weak = daily[daily.weak].drop_duplicates(group+['family'])
    both = weak.groupby(group).size().rename('operators').reset_index()
    both = both.merge(daily.groupby(group,as_index=False).strong.max(),on=group)
    both = both[(both.operators>=2)&~both.strong]
    multi = daily[daily.weak].merge(both[group+['operators']],on=group)
    multi = multi.sort_values(['operators','day'],ascending=False).drop_duplicates(KEY)
    bins = bins.merge(multi[KEY+['operators','day']].rename(columns={'day':'shared_day'}),on=KEY,how='left')
    bins['operators'] = bins.operators.fillna(0).astype(int)
    bins['candidate'] = (bins.weak_days>0)&(bins.strong_days==0)
    return bins


def label_places(bins):
    with sqlite3.connect((BASE/'places.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        places = pd.read_sql_query('SELECT lat,lon,name,state FROM places',db)
        areas = dict(db.execute('SELECT code,name FROM areas'))
    dist,idx = cKDTree(places[['lat','lon']].to_numpy()*SCALE).query(bins[['lat','lng']].to_numpy()*SCALE)
    bins['near'] = np.where(dist<=35,places.name.to_numpy()[idx],'Unknown')
    bins['state_code'] = np.where(dist<=35,places.state.to_numpy()[idx],'')
    bins['state'] = bins.state_code.map(areas).fillna('Unknown')


def udt_check(bins):
    bins['udt_p50'] = np.nan
    bins['udt_m'] = np.nan
    path = BASE/'udt/coverage.sqlite'
    if not path.exists():
        return
    with sqlite3.connect(path.as_uri()+'?mode=ro',uri=True) as db:
        cells = pd.read_sql_query("""SELECT family,tech,center_lat,center_lng,p50 FROM cells
          WHERE p50 BETWEEN -150 AND -30 AND tech IN ('4G','5G')""",db)
    for (op,t),part in cells.groupby(['family','tech']):
        subset = bins[(bins.family==op)&(bins.tech==t)]
        tree = cKDTree(part[['center_lat','center_lng']].to_numpy()*SCALE)
        d,i = tree.query(subset[['lat','lng']].to_numpy()*SCALE)
        close = d<=.15
        bins.loc[subset.index[close],'udt_p50'] = part.p50.to_numpy()[i[close]]
        bins.loc[subset.index[close],'udt_m'] = np.round(d[close]*1000)


def overlays(bins):
    with sqlite3.connect(DB.as_uri()+'?mode=ro',uri=True) as db:
        jobs = db.execute("SELECT op,tech,x,y,name FROM jobs WHERE state='cached'").fetchall()
    files = {(f,t,x,y):name for f,t,x,y,name in jobs if f!='bsnl'}
    regions = {name.split('_')[0]:name for f,t,x,y,name in jobs if f=='bsnl'}
    bins['mapped'] = np.nan
    for (op,t),group in bins.groupby(['family','tech']):
        if op=='bsnl':
            if t!='4G':
                continue
            for state,part in group.groupby(group.state_code.map(STATES)):
                if state not in regions:
                    continue
                names = [regions[state]]
                metro = {'westbengal':'kolkata','tamilnadu':'chennai'}.get(state)
                if metro in regions:
                    names.append(regions[metro])
                bins.loc[part.index,'mapped'] = polygon_mask(part[['lat','lng']].to_numpy(),
                    [dict(name=name) for name in names])
            continue
        px = pixels(group[['lat','lng']].to_numpy())
        for (x,y),idx in group.groupby([px[:,0]//256,px[:,1]//256]).indices.items():
            name = files.get((op,t,x,y))
            if name:
                u,v = (px[idx]%256).T
                bins.loc[group.index[idx],'mapped'] = classify(op,t,image((CACHE/name).read_bytes())[v,u])
    return len(files),len(regions)


def export(frame,name):
    temp = ROOT/(name+'.tmp')
    frame = frame.copy()
    for col in ('near','state'):
        frame[col] = frame[col].str.replace(r'^([=+@-])',r"'\1",regex=True)
    frame.to_csv(temp,index=False,float_format='%.6f',encoding='utf-8-sig')
    temp.replace(ROOT/(name+'.csv'))


def audit():
    files = sorted((BASE.parent/'trai/india/points').glob('*.parquet'))
    if not files:
        raise ValueError('No drive tests yet')
    bins = summarize(observations(files))
    print('Grouped',len(bins),flush=True)
    label_places(bins)
    udt_check(bins)
    tiles,regions = overlays(bins)
    scores = {}
    for (op,t),g in bins.groupby(['family','tech']):
        row = compare(g.mapped.to_numpy(),g.dbm.to_numpy())
        row.update(weak=int(g.candidate.sum()),repeat=int((g.candidate&(g.weak_days>=2)).sum()),
                   over=int((g.candidate&(g.mapped==1)).sum()))
        scores[op+' '+t] = row
    bins['udt_support'] = bins.udt_p50<LIMIT
    bins['over'] = bins.mapped==1
    weak = bins[bins.candidate].sort_values(['operators','weak_days','udt_support','over','dbm'],
            ascending=[False,False,False,False,True]).copy()
    weak['reason'] = np.select([weak.operators>=2,weak.weak_days>=2,weak.udt_support,weak.over],
        ['Multiple operators','Repeat dates','Nearby UDT weak','Map predicts coverage'],default='Single drive day')
    cols = ['a','b','lat','lng','near','state','family','tech','dbm','times','days','last','mapped','udt_p50','udt_m']
    export(weak[cols+['weak_days','operators','shared_day','reason']],'weak_signal')
    export(bins.loc[bins.mapped.notna(),cols],'map_matches')
    sites = weak.drop_duplicates(['a','b'])
    def preview(frame):
        return json.loads(frame.drop_duplicates(['a','b']).head(12)[['near','state','lat','lng','family',
            'tech','dbm','weak_days','operators','reason','last','shared_day','mapped']].to_json(
                orient='records',date_format='iso'))
    summary = dict(at=time.time(),tiles=tiles,regions=regions,files=len(files),scores=scores,
        bins=len(bins),matched=int(bins.mapped.count()),weak=len(weak),locations=len(sites),
        repeat=int((weak.weak_days>=2).sum()),multi=int((sites.operators>=2).sum()),
        over=int(weak.over.sum()),udt=int(weak.udt_support.sum()),
        first_day=bins['last'].min().date().isoformat(),last_day=bins['last'].max().date().isoformat(),
        top=preview(sites),revisits=preview(weak[weak.weak_days>=2]),
        conflicts=preview(weak[weak.over]),shared=preview(weak[weak.operators>=2]))
    write(ROOT/'evidence.json',summary)
    print({k:v for k,v in summary.items() if isinstance(v,int)},flush=True)


if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'evidence.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'pause').exists():
            try:
                write(ROOT/'audit_status.json',dict(phase='Checking',at=time.time()))
                audit()
                write(ROOT/'audit_status.json',dict(phase='Watching',at=time.time()))
            except Exception:
                traceback.print_exc()
                write(ROOT/'audit_status.json',dict(phase='Retry pending',at=time.time()))
            for _ in range(120):
                if (ROOT/'pause').exists():
                    break
                time.sleep(5)

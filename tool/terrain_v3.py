"""Research only. Compare V3 with V2 on identical folds, never promote predictions."""
import json
import sqlite3
import time
import tempfile
import h3
import joblib
import numpy as np
import pandas as pd
import pyarrow.parquet as pq
from scipy.spatial import cKDTree

from fusion_v2 import intervals, paired
from regional import radio_codes
from study import BASE,write
from terrain_engine import terrain
from train_route_pilot import OUT, SCALE, SUPPORT, forest, interpolate, route
from operator_maps import sample, compare

ROOT = BASE/'v3'
DEST = OUT/'v3'


def read(path):
    return json.loads(path.read_bytes()) if path.exists() else {}


def context(road):
    meta = read(ROOT/'ookla.json')
    lo,hi = road.min(axis=0)/SCALE-.08,road.max(axis=0)/SCALE+.08
    perf = pd.DataFrame(columns=['tile_y','tile_x','avg_d_kbps','avg_u_kbps','avg_lat_ms','tests'])
    if meta:
        perf = pq.read_table(ROOT/meta['file'],columns=list(perf.columns),
            filters=[('tile_y','>=',lo[0]),('tile_y','<=',hi[0]),
                     ('tile_x','>=',lo[1]),('tile_x','<=',hi[1])]).to_pandas()
        perf = perf.dropna()
        perf = perf[perf.tests>0].reset_index(drop=True)
    osm = read(BASE/'cells/osm-mobile.json')
    mapped = np.array([(s['lat'],s['lng']) for s in osm.get('sites',[])]).reshape(-1,2)*SCALE
    fresh = read(ROOT/'cells.json')
    cell = pd.DataFrame(columns=['family','lat','lon','radio'])
    if fresh:
        cell = pq.read_table(ROOT/fresh['file'],columns=['lat','lon','net','mcc','radio']).to_pandas()
        cell['family'] = (1000*cell.mcc+cell.net).map(radio_codes())
    api = read(DEST/'api_cells.json').get('sites',[])
    if api:
        cell = pd.concat([cell,pd.DataFrame(api)],ignore_index=True)
    with sqlite3.connect((BASE/'udt/coverage.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        regional = {(f,t,c):(v,n) for f,t,c,v,n in db.execute('SELECT family,tech,h3,p50,n FROM regional')}
    return perf,mapped,cell,regional,meta,osm


def auxiliary(q,perf,mapped):
    d,idx = cKDTree(perf[['tile_y','tile_x']].to_numpy()*SCALE).query(q)
    match = d<=.5
    out = pd.DataFrame(dict(speed_tile=match.astype(int),
        osm_distance_km=cKDTree(mapped).query(q)[0].clip(max=5)))
    for col in ['avg_d_kbps','avg_u_kbps','avg_lat_ms','tests']:
        out[col] = 0.
        if match.any():
            out.loc[match,col] = np.log1p(perf[col].to_numpy(dtype=float)[idx[match]])
    return out


def region_profile(f,t,addresses,regional):
    # Exclusive finest match. A parent and child can describe the same observations.
    return np.array([next(((res,*regional[f,t,c]) for res,c in levels if (f,t,c) in regional),
                          (0,np.nan,0)) for levels in addresses])


def run():
    DEST.mkdir(exist_ok=True)
    write(DEST/'status.json',dict(phase='Matching sources',at=time.time()))
    km,lat,lon = route()
    road = np.c_[lat,lon]*SCALE
    perf,mapped,cell,regional,meta,osm = context(road)
    road_extra = auxiliary(road,perf,mapped)
    addresses = [[(r,h3.latlng_to_cell(y,x,r)) for r in (8,7,6)] for y,x in zip(lat,lon)]
    fusion = read(OUT/'fusion_v2/current.json')
    pilot = read(OUT/'refresh/current.json')
    layers = {}
    if fusion and pilot.get('version')==fusion['version']:
        layers = joblib.load(OUT/'fusion_v2'/fusion['folder']/'terrain.joblib')
    context_mask = np.zeros(len(km)-1,dtype=bool)
    existing,passed = context_mask.copy(),context_mask.copy()
    rows,models,metrics = [],{},{}
    profiles = {}
    for f in ('airtel','jio','vi','bsnl'):
        for t in ('4G','5G'):
            a = region_profile(f,t,addresses,regional)
            profiles[f,t] = a
            context_mask |= intervals(a[:,0]>0)
    plan = read(DEST/'operators.json')
    operator = {}
    matches = {}
    observed = {}
    road_maps = pd.DataFrame(dict(km=km,lat=lat,lng=lon))
    for f,t in [('bsnl','4G')]+[(o,t) for o in ('airtel','jio','vi') for t in ('4G','5G')]:
        layer = layers.get((f,t))
        points = np.c_[lat,lon]
        if layer:
            points = np.vstack([points,layer['points']/SCALE])
        values = sample(plan,f,t,points)
        on_road,obs = values[:len(road)],values[len(road):]
        name = f+' '+t
        observed[name] = obs
        road_maps[name] = on_road
        matches[name] = intervals(on_road==1)
        n = layer['idt_bins'] if layer else 0
        operator[name] = dict(**compare(obs[:n],layer['values'][:n] if layer else np.array([])),
            sampled=round(float(np.diff(km)[intervals(np.isfinite(on_road))].sum()),3),
            positive=round(float(np.diff(km)[matches[name]].sum()),3),used=False)
    for i,((f,t),layer) in enumerate(layers.items()):
        write(DEST/'status.json',dict(phase='Validating',index=i+1,total=len(layers),at=time.time()))
        p,y,sites = layer['points'],layer['values'],layer['sites']
        n = layer['idt_bins']
        X,F = terrain(p,sites),terrain(road,sites)
        extra = auxiliary(p,perf,mapped)
        R = road_extra.copy()
        active = cell[(cell.family==f)&(cell.radio==('LTE' if t=='4G' else 'NR'))]
        if len(active):
            tree = cKDTree(active[['lat','lon']].to_numpy()*SCALE)
            extra['recent_cell_km'] = tree.query(p)[0].clip(max=5)
            R['recent_cell_km'] = tree.query(road)[0].clip(max=5)
        XX = pd.concat([X,extra],axis=1)
        name = f+' '+t
        comparison = operator[name]
        # Test the incremental value against unmodified V3 on the exact same folds.
        # The map is never used as an observed target or to extend 1 km support.
        if comparison['tested']>=30:
            obs = observed[name]
            if len(np.unique(obs[:n][np.isfinite(obs[:n])]))==2:
                trial = XX.assign(operator_mask=np.nan_to_num(obs,nan=-1.))
                check = paired(p,y,trial,n,None,reference=XX)
                comparison.update(before=check['pilot'],after=check['mae'])
                if (check['held']>=30 and check['mae']<check['pilot'] and
                        comparison['balanced'] is not None and comparison['balanced']>.5):
                    comparison['used'] = True
                    XX = trial
                    R['operator_mask'] = road_maps[name].fillna(-1.)
        score = paired(p,y,XX,n,None,reference=X)
        score['v2'] = score.pop('pilot')
        score['passed'] = bool(score['passed'] and layer['passed'])
        metrics[f+' '+t] = score
        model = forest().fit(XX,y)
        local,distance = interpolate(p,y,road)
        old = cKDTree(p[:n]).query(road)[0]<=SUPPORT
        ok = old | ((distance<=SUPPORT)&score['passed'])
        existing |= intervals(old)
        passed |= intervals(ok)
        pred = (local+model.predict(pd.concat([F,R],axis=1)))/2
        models[f,t] = dict(model=model,points=p,values=y,sites=sites,idt_bins=n,passed=score['passed'])
        res,coarse,counts = profiles[f,t].T
        rows.append(pd.DataFrame(dict(km=km,lat=lat,lng=lon,family=f,tech=t,
            regional_res=res,regional_p50=coarse,regional_n=counts,operator_mask=road_maps[name],
            speed_tile=R.speed_tile,osm_within_5km=R.osm_distance_km<5,
            estimated_dbm=np.where(ok,pred,np.nan),idt=old)))
    def length(mask):
        return round(float(np.diff(km)[mask].sum()),3)
    speed = intervals(road_extra.speed_tile.to_numpy()==1)
    old = read(DEST/'current.json')
    result = dict(validated=time.time(),runs=old.get('runs',0)+int(bool(layers)),layers=metrics,
        ookla=meta.get('file','')[:10],osm=osm.get('source'),v2=fusion.get('signature'),
        regional=length(context_mask),speed=length(speed),mapped=length(intervals(road_extra.osm_distance_km.to_numpy()<5)),
        total=round(float(km[-1]),3),recent_cells=len(cell))
    for name,mask in matches.items():
        operator[name]['gap'] = length(mask&~existing) if layers else None
    result.update(operators=operator,operator_batch=plan.get('finished'))
    result['map_scope'] = plan.get('scope','pilot')
    if layers:
        # Same layer must paint both endpoints. Union intervals, never sum networks.
        raster = {k:m for k,m in matches.items() if not k.startswith('bsnl ')}
        covered = np.any(list(raster.values()),axis=0)
        any_map = covered | matches['bsnl 4G']
        gaps = ~existing
        result.update(raster_gap=length(gaps&covered),any_map_gap=length(gaps&any_map))
        pilot_file = DEST/'pilot_operator_samples.csv'
        if pilot_file.exists():
            before = pd.read_csv(pilot_file)
            if len(before)==len(km) and np.allclose(before.km,km):
                previous = np.any([intervals(before[k].to_numpy()==1) for k in raster],axis=0)
                result.update(pilot_gap=length(gaps&previous),new_map_gap=length(gaps&covered&~previous))
        audit = pd.DataFrame(dict(start_km=km[:-1],end_km=km[1:],idt_gap=gaps,
            raster_positive=covered,any_operator_positive=any_map,validated=passed,**matches))
        audit.to_csv(DEST/'map_intervals.tmp',index=False)
        (DEST/'map_intervals.tmp').replace(DEST/'map_intervals.csv')
    road_maps.to_csv(DEST/'operator_samples.tmp',index=False)
    (DEST/'operator_samples.tmp').replace(DEST/'operator_samples.csv')
    if layers:
        target = type(DEST)(tempfile.mkdtemp(dir=DEST,prefix='run-'))
        result.update(folder=target.name,missing=length(~existing),regional_gap=length(context_mask&~existing),
            speed_gap=length(speed&~existing),recovered=length(passed&~existing))
        pd.concat(rows).to_csv(target/'predictions.csv',index=False)
        pd.DataFrame(metrics).T.to_csv(target/'validation.csv')
        pd.DataFrame(operator).T.to_csv(target/'operator_validation.csv')
        joblib.dump(models,target/'model.joblib',compress=3)
        write(target/'summary.json',result)
    # An upstream refresh may be in progress. Retain the last coherent model.
    if layers or not read(DEST/'current.json').get('folder'):
        write(DEST/'current.json',result)
    write(DEST/'status.json',dict(phase='Watching' if layers else 'Waiting for V2',at=time.time()))
    print(OUT.name,result['runs'],result.get('speed_gap'),result.get('regional_gap'))


if __name__=='__main__':
    run()

"""Offline historical RSRP experiment. No network or production writes with cached route."""
from functools import lru_cache
import json
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from sklearn.ensemble import ExtraTreesRegressor
from sklearn.model_selection import GroupKFold
import joblib
import rasterio
import pyarrow.parquet as pq

from export_trai_idt import geohash
from india_elevation import ROOT as DEM
from route_pilot import route, DATA, ROOT, OUT
from regional import KEY, PILOT, radio_codes

# Local operator codes from the accompanying AP/Telangana network table.
CODES = {404049:'airtel',404073:'bsnl',404007:'vi',404013:'vi',405908:'vi',405854:'jio'}
SCALE = np.array([111.,106.])  # lat/lng degrees to approximate km in this corridor
SUPPORT = 1.0


def xy(frame):
    return frame[['lat','lng']].to_numpy() * SCALE


def cells():
    parts = []
    w,s,e,n = REGION['bounds'] if REGION else (78.1,15.9,79.15,17.7)
    for m in (404,405):
        for d in pd.read_csv(DATA/f'cells/{m}.csv.gz', chunksize=150000,
                             usecols=['radio','mcc','mnc','lat','long']):
            d = d.loc[(d.radio=='LTE') & d.lat.between(s-.1,n+.1) &
                      d.long.between(w-.1,e+.1)].copy()
            d['family'] = (1000*d.mcc+d.mnc).map(CODES)
            parts.append(d.dropna())
    return pd.concat(parts).rename(columns={'long':'lng'}).drop_duplicates(['family','lat','lng'])


WINDOW = [('lat','>=',16.),('lat','<=',17.65),('lng','>=',78.3),('lng','<=',79.05)]
REGION = None
if KEY != PILOT:
    REGION = json.loads((OUT/'regional.json').read_bytes())
    west,south,east,north = REGION['bounds']
    SCALE[1] = REGION['longitude_km']
    CODES = radio_codes()
    WINDOW = [('lat','>=',south),('lat','<=',north),('lng','>=',west),('lng','<=',east)]


class Waiting(Exception):
    """Insufficient evidence to validate a regional candidate yet."""


def measurements(files=None):
    tables = []
    cols = ['family','tech','lat','lng','dbm']
    for name,z in [('corridor',10),('hyderabad',12)]:
        source = ROOT.parent/f'{name}_idt_points.csv'
        if source.exists() and (not REGION or (south<=17.65 and north>=17.17 and west<=79.05 and east>=78.3)):
            d = pd.read_csv(source,usecols=cols)
            tables.append(d.assign(z=z))
    if files is None:
        files = sorted((ROOT/'points').glob('*.parquet'))
    if files:
        raw = pq.read_table(files, columns=['family','lat','lng','rsrp','ssRsrp'],
            filters=WINDOW).to_pandas()
        for tech,metric in [('4G','rsrp'),('5G','ssRsrp')]:
            tables.append(raw.assign(tech=tech,dbm=pd.to_numeric(raw[metric],errors='coerce'),z=15)[cols+['z']])
    if not tables:
        raise Waiting('Waiting for published TRAI readings')
    d = pd.concat(tables,ignore_index=True)
    d = d[d.dbm.between(-150,-30)].copy()
    if REGION:
        _,lat,lng = route()
        distance = cKDTree(np.c_[lat,lng]*SCALE).query(xy(d))[0]
        d = d.loc[distance<=REGION['buffer_km']].copy()
    if d.empty:
        raise Waiting('No usable 4G or 5G readings near the route yet')
    d[['a','b']] = np.floor(xy(d)*4).astype(int)
    keys = ['family','tech','a','b']
    # One median per 250 m bin. Never stack multiple zooms of the same bin.
    d = d[d.z == d.groupby(keys).z.transform('max')]
    return d.groupby(keys,as_index=False).agg(lat=('lat','median'),lng=('lng','median'),
        dbm=('dbm','median'),n=('dbm','size'),zoom=('z','max'))


@lru_cache(maxsize=8)
def raster(y,x):
    path = DEM/f'Copernicus_DSM_COG_10_N{y:02}_00_E{x:03}_00_DEM.tif'
    with rasterio.open(path) as ds:
        return ds.read(1),ds.transform


def elevation(points):
    ll = points / SCALE
    out = np.empty(len(ll))
    tiles = np.floor(ll).astype(int)
    for y,x in np.unique(tiles,axis=0):
        mask = (tiles[:,0]==y)&(tiles[:,1]==x)
        data,t = raster(y,x)
        ys,xs = ll[mask].T
        i = np.floor((ys-t.f)/t.e).astype(int).clip(0,data.shape[0]-1)
        j = np.floor((xs-t.c)/t.a).astype(int).clip(0,data.shape[1]-1)
        out[mask] = data[i,j]
    if not np.all(np.isfinite(out) & (out > -500) & (out < 9000)):
        raise ValueError('Missing or invalid elevation')
    return out


def features(q,sites):
    dist = np.full(len(q),np.nan)
    count = np.zeros(len(q),dtype=int)
    if len(sites):
        tree = cKDTree(sites)
        dist = tree.query(q)[0]
        count = tree.query_ball_point(q,1.,return_length=True)
    h = elevation(q)
    offsets = np.array([[0,0],[.25,0],[-.25,0],[0,.25],[0,-.25]])
    relief = np.ptp(np.array([elevation(q+off) for off in offsets]),axis=0)
    out = pd.DataFrame(dict(elevation_m=h,relief_m=relief))
    if len(sites):
        out['nearest_lte_km'] = dist
        out['lte_positions_1km'] = count
    return out


def interpolate(base,values,q):
    distances,idx = cKDTree(base).query(q,k=min(len(base),6))
    if distances.ndim == 1:
        distances,idx = distances[:,None],idx[:,None]
    weights = 1 / np.maximum(.05,distances)**2
    return np.sum(values[idx]*weights,axis=1)/weights.sum(axis=1),distances[:,0]


def forest():
    return ExtraTreesRegressor(n_estimators=80,min_samples_leaf=6,random_state=42,n_jobs=2)


def validate(p, X, y):
    groups = np.unique(np.floor(p/2),axis=0,return_inverse=True)[1].ravel()
    if len(np.unique(groups)) < 5:
        raise Waiting('Fewer than five spatial blocks')
    errors = []
    for train,test in GroupKFold(5).split(p,y,groups):
        # Guard against adjacent bins leaking nearly identical readings across a block edge.
        train = train[cKDTree(p[test]).query(p[train])[0] >= .25]
        if not len(train):
            raise Waiting('Insufficient separation between folds')
        local,distance = interpolate(p[train],y[train],p[test])
        ml = forest().fit(X.iloc[train],y[train]).predict(X.iloc[test])
        errors.append(pd.DataFrame(dict(distance=distance,median=np.abs(y[test]-np.median(y[train])),
                                        idw=np.abs(y[test]-local),trees=np.abs(y[test]-ml),
                                        blend=np.abs(y[test]-(local+ml)/2))))
    e = pd.concat(errors)
    supported = e[e.distance<=SUPPORT]
    if len(supported)<30:
        raise Waiting('Insufficient held-out bins')
    scores = supported.drop(columns='distance').mean()
    return dict(held_out=len(supported),blocks=int(np.unique(groups).size),
                **{k:round(v,3) for k,v in scores.items()},selected=scores.idxmin())


def train(obs, output):
    km,lat,lng = route()
    road = pd.DataFrame(dict(km=km,lat=lat,lng=lng,cell=[geohash(y,x) for y,x in zip(lat,lng)]))
    q = xy(road)
    towers = cells()
    results, metrics, bundle = [], [], {}
    for (family,tech),d in obs.groupby(['family','tech']):
        if len(d)<100:
            continue
        sites = xy(towers[towers.family==family])
        p,y = xy(d),d.dbm.to_numpy()
        X = features(p,sites)
        F = features(q,sites)
        try:
            stats = validate(p,X,y)
        except Waiting:
            continue
        model = forest().fit(X,y)
        local,dist = interpolate(p,y,q)
        ml = model.predict(F)
        options = dict(idw=local,trees=ml,blend=(local+ml)/2,median=np.full(len(q),np.median(y)))
        ok = dist<=SUPPORT
        if not ok.any():
            continue
        estimate = np.where(ok,options[stats['selected']],np.nan)
        results.append(pd.concat([road,F],axis=1).assign(family=family,tech=tech,
            nearest_bin_km=dist,estimated_dbm=estimate,method=np.where(ok,stats['selected'],'unknown')))
        supported_km = np.diff(km)[ok[1:] & ok[:-1]].sum()
        metrics.append(dict(family=family,tech=tech,bins=len(d),lte_sites=len(sites),
            supported_km=round(supported_km,2),**stats))
        bundle[family,tech] = dict(model=model,sites=sites,points=p,values=y,method=stats['selected'])
    if not metrics:
        raise Waiting('Need 100 locations, five spatial blocks, 30 holdouts and nearby route data per layer')
    pd.concat(results).to_csv(output/'route_predictions.csv',index=False,float_format='%.6f')
    obs.to_csv(output/'training_bins.csv',index=False)
    report = pd.DataFrame(metrics)
    report.to_csv(output/'validation.csv',index=False)
    joblib.dump(bundle,output/'pilot.joblib',compress=3)
    print(report.to_string(index=False))
    print('Zoom bins',obs.zoom.value_counts().to_dict())


if __name__ == '__main__':
    from watch_route_pilot import run
    run(once=True)

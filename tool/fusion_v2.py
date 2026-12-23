"""Train a shadow terrain model using regional IDT snapshots and UDT medians."""
import hashlib
import json
import sqlite3
import tempfile
import time

import joblib
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from sklearn.model_selection import GroupKFold

from study import BASE, write
from terrain_engine import terrain
from train_route_pilot import OUT, SCALE, SUPPORT, forest, interpolate, route, xy

DEST = OUT/'fusion_v2'


def merge_bins(points, values, cells):
    # One target per 250 m bin. Neither a repeated hexagon nor a busy location
    # should dominate the model. Preserve the observed IDT median where available.
    cells = cells.copy()
    cells[['a','b']] = np.floor(xy(cells)*4).astype(int)
    occupied = set(map(tuple,np.floor(points*4).astype(int)))
    u = cells.groupby(['a','b'])[['lat','lng','dbm']].median()
    u = u.loc[~u.index.isin(occupied)]
    return np.vstack((points,xy(u))), np.r_[values,u.dbm.to_numpy()]


def paired(p, y, X, n, method, reference=None):
    # Derive the folds from IDT only, so incoming hexagons cannot change
    # the IDT test set. Assign new blocks deterministically to the same folds.
    blocks = np.floor(p/2).astype(int)
    groups = np.unique(blocks[:n],axis=0,return_inverse=True)[1].ravel()
    fold = np.empty(len(p),dtype=int)
    for i,(_,test) in enumerate(GroupKFold(5).split(p[:n],y[:n],groups)):
        fold[test] = i
    mapping = dict(zip(map(tuple,blocks[:n]),fold[:n]))
    fold[n:] = [mapping.get((a,b),(a*31+b)%5) for a,b in blocks[n:]]
    remote = cKDTree(p[:n]).query(p)[0]>SUPPORT
    errors = []
    for i in range(5):
        test = np.flatnonzero(fold==i)
        train = np.flatnonzero(fold!=i)
        train = train[cKDTree(p[test]).query(p[train])[0]>=.25]
        old = train[train<n]
        if not len(old):
            raise ValueError('No separated IDT training bins')
        local,dist = interpolate(p[train],y[train],p[test])
        pred = (local+forest().fit(X.iloc[train],y[train]).predict(X.iloc[test]))/2
        idw,prior = interpolate(p[old],y[old],p[test])
        if reference is None:
            trees = forest().fit(X.iloc[old,:-4],y[old]).predict(X.iloc[test,:-4])
            baseline = dict(trees=trees,idw=idw,blend=(trees+idw)/2,median=np.median(y[old]))[method]
        else:
            baseline = (local+forest().fit(reference.iloc[train],y[train]).predict(reference.iloc[test]))/2
        errors.append(pd.DataFrame(dict(idt=(test<n)&(prior<=SUPPORT),
            gap=remote[test]&(dist<=SUPPORT),fold=i,baseline=abs(baseline-y[test]),
            error=abs(pred-y[test]),median=abs(np.median(y[train])-y[test]))))
    e = pd.concat(errors)
    a,g = e[e.idt],e[e.gap]
    return dict(held=len(a),pilot=round(a.baseline.mean(),4) if len(a) else None,
                mae=round(a.error.mean(),4) if len(a) else None,gap_held=len(g),
                gap_mae=round(g.error.mean(),4) if len(g) else None,
                passed=bool(len(a)>=30 and a.error.mean()<=a.baseline.mean() and
                            len(g)>=30 and g.fold.nunique()==5 and g.error.mean()<g['median'].mean()))


def intervals(mask):
    return mask[1:] & mask[:-1]


def run():
    pointer = OUT/'refresh/current.json'
    current = json.loads(pointer.read_bytes())
    version = current['version']
    snapshot = pointer.parent/version
    km,lat,lng = route()
    road = np.c_[lat,lng]*SCALE
    with sqlite3.connect((BASE/'udt/coverage.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        u = pd.read_sql_query("""SELECT family,tech,center_lat lat,center_lng lng,p50 dbm
          FROM cells WHERE tech IN ('4G','5G') AND p50 BETWEEN -150 AND -30
          AND center_lat BETWEEN ? AND ? AND center_lng BETWEEN ? AND ? ORDER BY family,tech,h3""",
          db,params=(lat.min()-.03,lat.max()+.03,lng.min()-.04,lng.max()+.04))
    u = u[cKDTree(road).query(xy(u))[0]<=1.]
    layers = joblib.load(snapshot/'pilot.joblib')
    merged = {}
    digest = hashlib.sha256(('v1:'+version).encode())
    near = np.zeros(len(km)-1,dtype=bool)
    if len(u):
        for _,group in u.groupby(['family','tech']):
            near |= intervals(cKDTree(xy(group)).query(road)[0]<=.25)
    digest.update(near.tobytes())
    for key,layer in layers.items():
        cells = u[(u.family==key[0])&(u.tech==key[1])]
        p,y = merge_bins(layer['points'],layer['values'],cells)
        merged[key] = p,y
        digest.update(p.tobytes()+y.tobytes())
    signature = digest.hexdigest()
    state = DEST/'current.json'
    prev = json.loads(state.read_bytes()) if state.exists() else {}
    if signature == prev.get('signature'):
        return
    DEST.mkdir(exist_ok=True)
    target = type(DEST)(tempfile.mkdtemp(dir=DEST,prefix='run-'))
    initial = np.zeros(len(km)-1,dtype=bool)
    possible,accepted = initial.copy(),initial.copy()
    rows,models,stats = [],{},{}
    for i,(key,layer) in enumerate(layers.items()):
        name = ' '.join(key)
        write(DEST/'status.json',dict(phase='Validating',layer=name,index=i+1,total=len(layers),at=time.time()))
        p,y = merged[key]
        n = len(layer['points'])
        sites = layer['sites']
        X = terrain(p,sites)
        score = paired(p,y,X,n,layer['method'])
        stats[name] = dict(**score,idt=n,udt=len(p)-n)
        model = forest().fit(X,y)
        local,d = interpolate(p,y,road)
        old = cKDTree(p[:n]).query(road)[0]<=SUPPORT
        candidate = d<=SUPPORT
        allowed = old | (candidate & score['passed'])
        initial |= intervals(old)
        possible |= intervals(candidate)
        accepted |= intervals(allowed)
        pred = (local+model.predict(terrain(road,sites)))/2
        rows.append(pd.DataFrame(dict(km=km,lat=lat,lng=lng,family=key[0],tech=key[1],
            idt=old,candidate=candidate,estimated_dbm=np.where(allowed,pred,np.nan))))
        models[key] = dict(model=model,sites=sites,points=p,values=y,idt_bins=n,passed=score['passed'])
    def length(mask):
        return round(float(np.diff(km)[mask].sum()),4)
    result = dict(signature=signature,version=version,runs=prev.get('runs',0)+1,
        validated=time.time(),layers=stats,folder=target.name,missing=length(~initial),
        nearby=length(near & ~initial),potential=length(possible & ~initial),
        recovered=length(accepted & ~initial),remaining=length(~accepted))
    pd.concat(rows).to_csv(target/'route_predictions.csv',index=False)
    pd.DataFrame(stats).T.to_csv(target/'validation.csv')
    joblib.dump(models,target/'terrain.joblib',compress=3)
    write(target/'summary.json',result)
    if json.loads(pointer.read_bytes())['version']==version:
        write(state,result)
        print(json.dumps(result))


if __name__ == '__main__':
    run()

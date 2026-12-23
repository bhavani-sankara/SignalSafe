"""Offline comparison against the current regional pilot. Never promotes models."""
import json
import joblib
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree

from train_route_pilot import (OUT, SCALE, SUPPORT, route, elevation, features,
                               forest, interpolate, validate)

PROFILE_KM = 5.
STEPS = 100


def obstruction(heights):
    """Surface minus a straight ray from handset to hypothetical LTE proxy."""
    t = np.linspace(0,1,heights.shape[1])[None,1:-1]
    ray = (heights[:, :1]+1.5)*(1-t) + (heights[:, -1:]+30)*t
    gap = heights[:,1:-1]-ray
    return gap.max(axis=1), (gap>0).mean(axis=1)


def terrain(q, sites):
    result = features(q, sites)
    profile = np.zeros((len(q),4))
    if len(sites):
        # Nearest proxy only. Sub-pixel paths cannot resolve ridges.
        dist, idx = cKDTree(sites).query(q)
        valid = np.flatnonzero((dist>=.06)&(dist<=PROFILE_KM))
        t = np.linspace(0,1,STEPS+1)[None,:,None]
        for start in range(0,len(valid),512):
            rows = valid[start:start+512]
            line = q[rows,None,:] + t*(sites[idx[rows]]-q[rows])[:,None,:]
            h = elevation(line.reshape(-1,2)).reshape(len(rows),-1)
            peak, fraction = obstruction(h)
            profile[rows] = np.c_[np.ones(len(rows)),peak,fraction,h[:,-1]-h[:,0]]
    result[['has_profile','peak_intrusion_m','blocked_fraction','rise_m']] = profile
    return result


def run():
    root = OUT/'refresh'
    version = json.loads((root/'current.json').read_bytes())['version']
    snapshot = root/version
    baseline = pd.read_csv(snapshot/'validation.csv').set_index(['family','tech'])
    layers = joblib.load(snapshot/'pilot.joblib')
    km,lat,lng = route()
    road = np.c_[lat,lng]*SCALE
    metrics, predictions, models = [], [], {}
    for key, layer in layers.items():
        family,tech = key
        p,y,sites = layer['points'],layer['values'],layer['sites']
        X = terrain(p,sites)
        stats = validate(p,X,y)
        old = baseline.loc[key]
        if stats['held_out'] != old.held_out or stats['idw'] != old.idw:
            raise ValueError('Pilot validation changed. Refresh baseline first.')
        metrics.append(dict(family=family,tech=tech,held_out=stats['held_out'],
                            train_profiles=int(X.has_profile.sum()),
                            pilot_trees=old.trees,terrain_trees=stats['trees'],
                            pilot_blend=old.blend,terrain_blend=stats['blend'],
                            pilot_method=old.selected,pilot_mae=old[old.selected]))
        model = forest().fit(X,y)
        F = terrain(road,sites)
        local,distance = interpolate(p,y,road)
        estimate = (local+model.predict(F))/2
        ok = distance<=SUPPORT
        predictions.append(F.assign(km=km,lat=lat,lng=lng,family=family,tech=tech,
            nearest_bin_km=distance,method=np.where(ok,'terrain_blend','unknown'),
            estimated_dbm=np.where(ok,estimate,np.nan)))
        models[key] = dict(model=model,points=p,values=y,sites=sites,method='terrain_blend')
        print(family,tech,stats['held_out'],old.blend,stats['blend'],flush=True)
    output = OUT/'terrain_v2'/version
    output.mkdir(parents=True,exist_ok=True)
    pd.DataFrame(metrics).to_csv(output/'validation.csv',index=False)
    pd.concat(predictions).to_csv(output/'route_predictions.csv',index=False)
    joblib.dump(models,output/'terrain.joblib',compress=3)
    print(output)


if __name__ == '__main__':
    run()

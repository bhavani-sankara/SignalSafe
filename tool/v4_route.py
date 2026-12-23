"""Freeze the V3 recipe per route, refit without reserved blocks, then test both on road points."""
import sys,joblib,pandas as pd,numpy as np
from pathlib import Path
from scipy.spatial import cKDTree
from v4_data import read,write,folder,split,terrain,STRIDE
from v4_model import metrics,predict,score_bands,hide_roads,approved,gap_pass,separated
import terrain_v3 as v3
from v4_risk import screen,route_screen

def replay(layer,op,tech,road,hold,ctx):
    points,values,sites=layer['points'],layer['values'],layer['sites']
    ll=points/v3.SCALE
    ax=np.floor(ll*STRIDE*4).astype(int)
    train=split(ax[:,0],ax[:,1])=='train'
    train&=cKDTree(hold).query(ll*STRIDE)[0]>=.25
    if train.sum()<30:
        return np.full(len(road),np.nan)
    p,y=points[train],values[train]
    perf,mapped,cell=ctx[:3]
    def features(q):
        x=pd.concat([v3.terrain(q,sites),v3.auxiliary(q,perf,mapped)],axis=1)
        names=list(layer['model'].feature_names_in_)
        if 'recent_cell_km' in names:
            subset=cell[(cell.family==op)&(cell.radio==('LTE' if tech=='4G' else 'NR'))]
            x['recent_cell_km']=cKDTree(subset[['lat','lon']].to_numpy()*v3.SCALE).query(q)[0].clip(max=5)
        if 'operator_mask' in names:
            plan=read(v3.DEST/'operators.json')
            x['operator_mask']=np.nan_to_num(v3.sample(plan,op,tech,q/v3.SCALE),nan=-1.)
        return x[names]
    old=v3.forest().fit(features(p),y).predict(features(road))
    local,dist=v3.interpolate(p,y,road)
    return np.where(dist<=1,(old+local)/2,np.nan)

def evaluate(dest,key,version):
    frozen=folder(key)/'v3'/version
    previous=joblib.load(frozen/'model.joblib')
    original=pd.read_csv(frozen/'predictions.csv')
    km,lat,lon=v3.route()
    ll=np.c_[lat,lon]
    road=terrain(ll)
    ctx=v3.context(ll*v3.SCALE)
    df=pd.read_parquet(dest/'dataset.parquet')
    X=np.load(dest/'features.npy')
    reports=read(dest/'layers.json')
    spells=pd.read_csv(dest/'weak-bursts.csv')
    results={}
    rows=[]
    alerts=[]
    union=np.zeros(len(km)-1,dtype=bool)
    for op,tech in df.groupby(['family','tech']).groups:
        layer=previous.get((op,tech))
        name=op+' '+tech
        path=dest/(op+'-'+tech+'.joblib')
        if not path.exists(): continue
        model,bands,idx=joblib.load(path)
        d=df[(df.family==op)&(df.tech==tech)]
        x=X[d.index]
        y=d.dbm.to_numpy()
        test=(d.role=='test').to_numpy()
        distances,near=cKDTree(road[:,:2]).query(x[:,:2])
        hit=test&(distances<=.15)
        matched=near[hit]
        # One vote per road position. Score IDT and UDT separately as well.
        obs=pd.DataFrame(dict(pos=matched,y=y[hit],source=d.source.to_numpy()[hit]))
        targets=obs.groupby('pos').y.median()
        pos=targets.index.to_numpy(dtype=int)
        truth=targets.to_numpy()
        p,dist=predict(model,road)
        radius=score_bands(bands,dist)
        old=original[(original.family==op)&(original.tech==tech)]
        if layer and len(old)==len(road)+1 and abs(old.km.iloc[-1]-old.km.iloc[-2])<1e-5:
            old=old.iloc[:-1]
        if layer and (len(old)!=len(road) or not np.allclose(old[['lat','lng']],ll,atol=1e-7,rtol=0)):
            raise ValueError('Road grid changed')
        live=old.estimated_dbm.to_numpy() if layer else np.full(len(km),np.nan)
        baseline=replay(layer,op,tech,ll*v3.SCALE,x[~(d.role=='train').to_numpy(),:2],ctx) if layer else live
        valid=np.isfinite(baseline[pos])&np.isfinite(live[pos])&(dist[pos]<=1)
        blocks=len(set((km[pos[valid]]//2).astype(int)))
        before=metrics(truth[valid],baseline[pos[valid]])
        after=metrics(truth[valid],p[pos[valid]])
        # The original production fit may have seen labels. It is an extra veto only.
        actual=metrics(truth[valid],live[pos[valid]])
        passed=approved(before,after,blocks,reports[name]) and approved(actual,after,blocks,reports[name])
        remote=~np.isfinite(live[pos])
        gap=metrics(truth[remote],p[pos[remote]])
        trials={}
        for length,t in hide_roads(x,y,idx,road,km,matched).items():
            target=targets.loc[t['positions']].to_numpy()
            trials[length]=dict(start=t['start'],**metrics(target,t['p']))
        eligible=(road[:,4]==0)&(radius<=15)&(abs(p+110)>radius)
        detector=dest/(op+'-'+tech+'-risk.joblib')
        screened=screen(joblib.load(detector) if detector.exists() else None,road,p,dist)
        screened,comparison=route_screen(truth[valid],p,screened,pos[valid])
        # The existing dBm regression and its publication tests stay unchanged.
        # A screen may veto optimistic estimates, never turn a warning into coverage.
        supported=(dist<=1)&(road[:,4]==0)
        extra=screened&(p>=-110)
        eligible&=~extra
        evidence=d.assign(pos=near,weak=y< -110)
        evidence=evidence[distances<=.15]
        votes=evidence.groupby('pos').weak.agg(['sum','size']).reindex(range(len(km)),fill_value=0)
        observed=votes['sum'].to_numpy()
        mixed=(observed>0)&(observed<votes['size'].to_numpy())
        brief=spells[(spells.family==op)&(spells.tech==tech)]
        short=np.zeros(len(km),dtype=bool)
        if len(brief):
            ds,ids=cKDTree(road[:,:2]).query(brief[['lat','lng']].to_numpy()*STRIDE)
            short[ids[ds<=.15]]=True
        eligible&=~((short|(observed>0))&(p>=-110))
        flag=(screened&supported)|(observed>0)|short
        reason=np.select([mixed,observed>0,short,extra],['Mixed observations','Observed weak','Short weak spell','Additional risk'],default='V4 weak')
        alerts.append(pd.DataFrame(dict(route=key,family=op,tech=tech,km=km,lat=lat,lng=lon,
            evidence=reason,short_spell=short,weak_rows=observed,total_rows=votes['size'].to_numpy(),
            support_km=dist,estimated_dbm=np.where(supported,p,np.nan)))[flag])
        risk=dict(**comparison,short=int(short.sum()),
            observed=int((observed>0).sum()),mixed=int(mixed.sum()),additional=int(extra.sum()),
            flagged=int(flag.sum()),unsupported=int((~supported).sum()))
        allowed=eligible&(dist<=1)&np.isfinite(live)&passed
        missing=~np.isfinite(live)
        edges=np.flatnonzero(np.diff(np.r_[False,missing,False]))
        for a,b in edges.reshape(-1,2):
            length=next((n for n in (1,5,10,25,50) if n>=(b-a)*.25),None)
            if length and passed and gap_pass(gap,len(set(km[pos[remote]]//2)),trials.get(str(length),{})):
                allowed[a:b]=eligible[a:b]&(dist[a:b]<=length)
        union|=allowed[:-1]&allowed[1:]&missing[:-1]&missing[1:]
        results[name]=dict(blocks=blocks,risk=risk,hasBaseline=bool(layer),before=before,after=after,original=actual,passed=passed,
            gap=gap,trials=trials,approved=int(allowed.sum()),calibrated=int(np.isfinite(radius).sum()),
            sources={s:metrics(g.y,p[g.pos.to_numpy()]) for s,g in obs.groupby('source')})
        rows.append(pd.DataFrame(dict(km=km,family=op,tech=tech,dbm=p,error90=radius,
            distance=dist,eligible=allowed,gap=missing)))
    if rows: pd.concat(rows).to_csv(dest/(key+'.csv'),index=False)
    if alerts: pd.concat(alerts).to_csv(dest/('risk-'+key+'.csv'),index=False,float_format='%.6f')
    write(dest/(key+'.json'),dict(version=version,layers=results,recovered=round(float(np.diff(km)[union].sum()),3)))

if __name__=='__main__': evaluate(Path(sys.argv[1]),*sys.argv[2:])

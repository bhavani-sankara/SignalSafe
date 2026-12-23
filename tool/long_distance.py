"""Blind road-window experiments. Outputs are research only, separate from app evidence."""
import os, time, hashlib, tempfile, traceback, sys
from pathlib import Path
import numpy as np
import pandas as pd
import joblib
from scipy.spatial import cKDTree
from sklearn.ensemble import ExtraTreesRegressor
from v4_data import ROOT as V4, BASE, read, write, terrain, STRIDE, folder
from v4_model import metrics, separated
from signal_v5 import context, RADIO, tune_threshold
from route_pilot import route
import road_context as rc

ROOT=BASE/'long_distance'
LENGTHS=(1,5,10,25,50)

def status(phase,**more):
    write(ROOT/'status.json',dict(phase=phase,at=time.time(),**more))

def forest(n,leaf):
    return ExtraTreesRegressor(n_estimators=n,max_depth=18,min_samples_leaf=leaf,
        max_features=.85,n_jobs=1,random_state=5627)

def folds(km,xy,length):
    # Only complete windows. Group nonadjacent windows to bound CPU on national jobs.
    total=int(np.floor(km[-1]/length))
    ids=np.floor(km/length).astype(int)
    for f in range(min(4,total)):
        hide=(ids<total)&(ids%4==f)
        path=hide.copy()
        path[1:] |= hide[:-1]
        # Include both endpoints and the surrounding corridor, even on hairpin bends.
        keep=cKDTree(xy[path]).query(xy)[0]>.625
        yield hide,keep

def position_labels(d,road):
    dist,ix=cKDTree(road).query(d[['lat','lng']].values*STRIDE)
    frame=d[['role','source','dbm']].assign(pos=ix).loc[dist<=.15]
    def values(role):
        return frame[frame.role==role].groupby('pos').dbm.median().reindex(range(len(road))).to_numpy()
    test,cal,train=map(values,('test','calibration','train'))
    cal[np.isfinite(test)]=np.nan
    train[np.isfinite(test)|np.isfinite(cal)]=np.nan
    return train,cal,test

def road_features(km,z,radio,mask):
    delta=np.gradient(z[:,:2],axis=0)
    heading=np.unwrap(np.arctan2(delta[:,1],delta[:,0]))
    slope=np.gradient(z[:,2])/np.maximum(.05,np.gradient(km))
    return np.c_[z,radio,mask,np.clip(slope,-100,100),np.abs(np.gradient(heading))]

def adapt(prior,features,km,train,keep):
    idx=np.flatnonzero(np.isfinite(train)&keep)
    if len(idx)<12: return prior.copy(),None
    err=train[idx]-prior[idx]
    model=forest(16,4).fit(features[idx],err)
    dist,near=cKDTree(km[idx,None]).query(km[:,None],k=4)
    w=1/np.maximum(.25,dist)**2
    local=np.sum(err[near]*w,axis=1)/w.sum(axis=1)
    alpha=np.exp(-dist[:,0]/2)
    delta=alpha*local+(1-alpha)*model.predict(features)*min(.8,len(idx)/120)
    return np.round(np.clip(prior+delta,-150,-30),1),model

def warning(p,cal,valid,risk):
    # Tune only against calibration cells for this gap length, never hidden tests.
    known=valid&np.isfinite(cal)&np.isfinite(p)
    if known.sum()<30 or (cal[known]>=-110).sum()<20:
        return p< -110,None
    cut=tune_threshold(risk[known],cal[known],p[known],cap=.15)
    return (p< -110)|(risk>=cut),float(cut)

def score(km,length,test,cal,p,b,valid,flag,cut):
    total=int(np.floor(km[-1]/length))
    testable=(km<total*length)&np.isfinite(test)
    sel=testable&np.isfinite(p)&valid
    ids=(km//length).astype(int)
    center=sel&(abs(km%length-length/2)<=length/4)
    a=metrics(test[sel],p[sel])
    ref=metrics(test[sel],b[sel])
    usable=np.isfinite(cal)&np.isfinite(p)&valid
    e=np.sort(abs(p[usable]-cal[usable]))
    radius=float(e[int(np.ceil(.9*(len(e)+1)))-1]) if len(e)>=30 else None
    windows=len(np.unique(ids[sel]))
    mid=len(np.unique(ids[center]))
    reasons=[]
    if windows<3 or mid<3 or a['n']<30: reasons.append('sparse')
    if a.get('weak',0)<5: reasons.append('few weak samples')
    if radius is None or radius>15: reasons.append('uncertainty')
    if a['n']:
        if a['mae']>8 or a['p90']>15: reasons.append('error')
        if (a['recall'] or 0)<.9 and a['weak']: reasons.append('missed weak')
        if a['mae']+.25>ref['mae'] or a['p90']>ref['p90'] or a['falseSafe']>ref['falseSafe']:
            reasons.append('baseline')
    missed=int(np.sum(sel&(test< -110)&~flag))
    alarms=int(np.sum(sel&(test>=-110)&flag))
    if alarms>.20*(a['n']-a.get('weak',0)): reasons.append('false alarms')
    return dict(warningMisses=missed,alarms=alarms,cut=cut,total=total,observed=len(np.unique(ids[testable])),tested=windows,mid=mid,
        positions=int(testable.sum()),candidate=a,baseline=ref,center=metrics(test[center],p[center]),
        calibration=len(e),radius=radius,reasons=reasons,passed=not reasons)

def experiment(km,z,f,train,cal,test,priors,valid,weak_prior):
    out={}
    audit=[]
    for length in LENGTHS:
        p=np.full(len(km),np.nan)
        b=p.copy()
        risk=np.zeros(len(km))
        alt=priors[1].copy()
        local=weak_prior.copy()
        for hide,keep in folds(km,z[:,:2],length):
            if not np.any(hide&(np.isfinite(cal)|np.isfinite(test))): continue
            p[hide]=adapt(priors[1],f,km,train,keep)[0][hide]
            b[hide]=adapt(priors[0],z,km,train,keep)[0][hide]
            ref,vote=rc.neighbours(km,f,train,keep,priors[1],weak_prior)
            alt[hide],local[hide]=ref[hide],vote[hide]
            idx=keep&np.isfinite(train)
            risk[hide]=weak_prior[hide]
            if idx.sum()>=30 and np.sum(train[idx]< -110)>=5:
                screen=forest(20,6).fit(f[idx],(train[idx]< -110).astype(float))
                risk[hide]=.5*(risk[hide]+screen.predict(f[hide]))
        risk=.65*risk+.35*np.clip((-p-75)/45,0,1)
        flag,cut=warning(p,cal,valid,risk)
        out[str(length)]=score(km,length,test,cal,p,b,valid,flag,cut)
        candidate,rank,params=rc.calibrate_trial(p,alt,risk,local,cal,valid)
        alert,threshold=warning(candidate,cal,valid,rank)
        trial=score(km,length,test,cal,candidate,b,valid,alert,threshold)
        old=out[str(length)]
        a,c=old['candidate'],trial['candidate']
        if c['n'] and (c['mae']>a['mae'] or c['p90']>a['p90'] or c['falseSafe']>a['falseSafe']
            or trial['warningMisses']>old['warningMisses'] or trial['alarms']>old['alarms']):
            trial['reasons'].append('regression')
            trial['passed']=False
        trial['parameters']=params
        old['trial']=trial
        sel=np.isfinite(test)&np.isfinite(p)
        audit.append(pd.DataFrame(dict(length=length,km=km[sel],start=(km[sel]//length)*length,
            observed=test[sel],context_dbm=candidate[sel],context_alert=alert[sel],predicted=p[sel],terrain_only=b[sel],supported=valid[sel],warning=flag[sel],risk=risk[sel])))
    return out,pd.concat(audit,ignore_index=True)

def run(v,r,signature):
    src=V4/v['folder']
    dest=Path(tempfile.mkdtemp(dir=ROOT,prefix='run-'))
    df=pd.read_parquet(src/'dataset.parquet')
    X=np.load(src/'features.npy')
    paths={}
    for key,info in v['routes'].items():
        km,lat,lng=route(output=folder(key))
        ll=np.c_[lat,lng]
        masks=pd.read_csv(folder(key)/'v3'/info['version']/'predictions.csv',
            usecols=['family','tech','km','operator_mask','lat','lng'])
        pts=masks.drop_duplicates('km').sort_values('km')
        if len(pts) and (len(pts)!=len(km) or not np.allclose(pts[['lat','lng']],ll,atol=.00001,rtol=0)):
            raise ValueError('Awaiting aligned route '+key)
        paths[key]=(km,ll,terrain(ll),masks)
    # No national training label within 1 km of ANY studied corridor.
    corridor=cKDTree(np.vstack([p[2][:,:2] for p in paths.values()]))
    outside=corridor.query(X[:,:2])[0]>1.15
    results={k:{} for k in paths}
    trials=[];estimates=[];models={}
    groups=df.groupby(['family','tech'])
    for (op,t),d in groups:
        name=op+' '+t
        status('Training '+name,done=len(models),total=len(groups))
        x=X[d.index]
        y=d.dbm.to_numpy()
        tr=d.role.to_numpy()=='train'
        idx=separated(x,tr&outside[d.index],~tr)
        if len(idx)<50:
            models[name]=dict(train=len(idx),reason='Insufficient national anchors')
            continue
        ll=np.vstack([d[['lat','lng']].values,*[p[1] for p in paths.values()]])
        radio,cache=context(op,t,ll)
        a=forest(32,6).fit(x[idx],y[idx])
        b=forest(32,6).fit(np.c_[x[idx],radio[idx]],y[idx])
        screen=forest(32,8).fit(np.c_[x[idx],radio[idx]],(y[idx]< -110).astype(float))
        models[name]=dict(train=len(idx),cache=cache)
        joblib.dump((a,b,screen),dest/(name+'.joblib'),compress=2)
        offset=len(d)
        for key,(km,coords,z,masks) in paths.items():
            status('Testing '+name+' on '+key,done=len(models)-1,total=len(groups))
            rr=radio[offset:offset+len(km)]
            offset+=len(km)
            layer=masks[(masks.family==op)&(masks.tech==t)]
            mask=layer.drop_duplicates('km').set_index('km').operator_mask.reindex(km).fillna(-1).to_numpy()
            f=road_features(km,z,rr,mask)
            prior=(a.predict(z),b.predict(np.c_[z,rr]))
            train,cal,test=position_labels(d,z[:,:2])
            valid=(rr[:,8]==1)&(z[:,4]==0)
            report,audit=experiment(km,z,f,train,cal,test,prior,valid,screen.predict(np.c_[z,rr]))
            results[key][name]=report
            trials.append(audit.assign(route=key,layer=name))
            # Production-like research replay uses train rows only. Never feed the app.
            pred,model=adapt(prior[1],f,km,train,np.ones(len(km),bool))
            if model is not None: joblib.dump((model,km,train,prior[1]),dest/(key+'-'+name+'.joblib'),compress=2)
            missing=~(np.isfinite(train)|np.isfinite(test)|np.isfinite(cal))
            estimates.append(pd.DataFrame(dict(route=key,layer=name,km=km,lat=coords[:,0],lng=coords[:,1],
                estimate_dbm=np.where(valid&missing,pred,np.nan),valid_path=valid,unmeasured=missing)))
    if not trials: raise ValueError('No eligible layers')
    pd.concat(trials).to_parquet(dest/'hidden.parquet',index=False)
    pd.concat(estimates).to_parquet(dest/'research.parquet',index=False)
    result=dict(folder=dest.name,signature=signature,v4=v['folder'],radio=r['folder'],at=time.time(),
        routes=results,models=models,lengths=LENGTHS)
    old=read(ROOT/'current.json')
    write(dest/'summary.json',result)
    write(ROOT/'current.json',result)
    status('Watching')
    import shutil
    for p in ROOT.glob('run-*'):
        if p.name not in (old.get('folder'),dest.name) and (p/'summary.json').exists():
            shutil.rmtree(p)

def cycle():
    v=read(V4/'current.json');r=read(RADIO/'current.json')
    if not v.get('routes') or r.get('v4')!=v.get('folder'):
        status('Waiting for matching propagation data')
        return
    signature=hashlib.sha256(Path(__file__).read_bytes()+Path(rc.__file__).read_bytes()+r['folder'].encode()).hexdigest()
    if read(ROOT/'current.json').get('signature')!=signature: run(v,r,signature)
    else: status('Watching')

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as lock:
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not any((p/'stop').exists() for p in (ROOT,V4,RADIO)):
            try: cycle()
            except Exception as exc:
                traceback.print_exc()
                status('Retry pending',error=str(exc)[:100])
                if '--watch' not in sys.argv: raise
            if '--watch' not in sys.argv: break
            time.sleep(90)

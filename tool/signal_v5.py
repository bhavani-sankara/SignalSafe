"""Shadow model. Never writes to a production feed or counts a prediction as a reading."""
import os
os.environ.setdefault('OMP_NUM_THREADS','1')
import sqlite3, hashlib, time, traceback, tempfile, shutil
from pathlib import Path
import joblib
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from sklearn.ensemble import ExtraTreesClassifier
from sklearn.isotonic import IsotonicRegression
from v4_data import ROOT as V4, BASE, read, write, folder, terrain, STRIDE
from v4_model import ranges, fit, predict, metrics, calibrate, score_bands
from remote_radio import ROOT as RADIO, COLUMNS
from field_checks import ROOT as FIELD

ROOT=BASE/'v5'
OPS=['airtel','bsnl','jio','vi']
GAPS=FIELD/'service_gaps.csv'

def status(phase,**extra):
    write(ROOT/'status.json',dict(phase=phase,at=time.time(),**extra))

def bands(p):
    return np.digitize(p,[-110,-95])

def score(y,p,flag):
    if not len(y): return dict(n=0)
    weak=y< -110
    recall=float(flag[weak].mean()) if weak.any() else None
    return dict(**metrics(y,p),accuracy=float((bands(y)==bands(p)).mean()),
        detected=recall, falseStrong=float((p[weak]>=-95).mean()) if weak.any() else None,
        falseAlarm=float(flag[~weak].mean()) if (~weak).any() else None)

def passes(s,b):
    return bool(s['n']>=100 and s['weak']>=20 and s['n']-s['weak']>=20 and
        s['accuracy']>=.85 and s['mae']<=8 and s['mae']<b['mae'] and
        s['detected']>=.9 and s['falseStrong']<=.05 and s['falseAlarm']<=.2
        and s['falseSafe']<=b['falseSafe'] and s['p90']<=b['p90'])

def rank_risk(clf,x,p,weight):
    # Continuous scores retain ordering when isotonic calibration has long plateaus.
    regression=np.clip((-p-70)/60,0,1)
    if clf is None: return regression
    return (1-weight)*clf.predict_proba(x)[:,1]+weight*regression

def tune_threshold(raw,y,p,cap=.18):
    # Never remove a regression warning. Count ties as one group.
    weak=y < -110
    fixed=p < -110
    safe=~weak
    negatives=np.sort(raw[safe&~fixed])[::-1]
    budget=max(0,int(cap*safe.sum())-int((safe&fixed).sum()))
    return float(np.nextafter(negatives[budget],np.inf)) if budget<len(negatives) else 0.

def upgrade(old,x,y,cal,p,cap=.18):
    clf=old[0]
    if cal.sum()<30 or (y[cal]>=-110).sum()<20: return old
    yc,pc=y[cal],p[cal]
    weak=yc< -110
    # Use a conservative regression-only rank on sparse layers.
    best=None
    for weight in ([0.,.3,.6,1.] if clf is not None else [1.]):
        raw=rank_risk(clf,x[cal],pc,weight)
        cut=tune_threshold(raw,yc,pc,cap)
        flag=(raw>=cut)|(pc< -110)
        quality=(int((flag&weak).sum()),-int((flag&~weak).sum()))
        if best is None or quality>best[0]: best=(quality,raw,cut,weight)
    _,raw,cut,weight=best
    iso=IsotonicRegression(out_of_bounds='clip').fit(raw,weak) if min(weak.sum(),(~weak).sum())>=15 else None
    return clf,iso,cut,weight

def detect(model,x,p):
    if len(model)==4:
        clf,iso,cut,w=model
        raw=rank_risk(clf,x,p,w)
        return (iso.predict(raw) if iso is not None else np.full(len(p),np.nan)),(raw>=cut)|(p< -110)
    clf,iso,cut=model
    if clf is None: return np.full(len(p),np.nan),p< -110
    prob=iso.predict(clf.predict_proba(x)[:,1])
    return prob,(prob>=cut)|(p< -110)

def detector(x,y,idx,cal,p):
    weak=y< -110
    if min(weak[idx].sum(),(~weak[idx]).sum(),weak[cal].sum(),(~weak[cal]).sum())<15:
        return None,None,None
    clf=ExtraTreesClassifier(n_estimators=36,min_samples_leaf=6,max_depth=18,
        class_weight='balanced',n_jobs=1,random_state=502).fit(x[idx],weak[idx])
    raw=clf.predict_proba(x[cal])[:,1]
    iso=IsotonicRegression(out_of_bounds='clip').fit(raw,weak[cal])
    prob=iso.predict(raw)
    def loss(c):
        alert=(prob>=c)|(p[cal]< -110)
        fp=alert[~weak[cal]].mean()
        return max(0.,fp-.20)*10+2*(~alert[weak[cal]]).mean()+fp
    return clf,iso,float(min(np.arange(.05,.96,.05),key=loss))

def context(op,t,ll):
    # Select one complete, immutable radio cache for both training and inference.
    index=pd.MultiIndex.from_arrays(np.round(ll*1e6).astype('int64').T,names=['y','x'])
    for path in sorted(RADIO.glob(op+t+'-*.parquet'),key=lambda p:p.stat().st_mtime,reverse=True):
        frame=pd.read_parquet(path)
        if set(COLUMNS)<=set(frame) and index.isin(frame.index).all():
            return frame.loc[index,COLUMNS].to_numpy(float),path.name
    raise ValueError('Waiting for aligned propagation cache '+op+t)

def reliability(y,p,dist,cal):
    # Empirical band precision on the calibration split, never the test split.
    keys=ranges(dist)*3+bands(p)
    result={}
    for key in np.unique(keys[cal]):
        group=cal&(keys==key)
        if group.sum()>=30:
            result[int(key)]=float((bands(y[group])==bands(p[group])).mean())
    return result

def paired(frame,held):
    if held.empty: return dict(n=0)
    road=frame.assign(layer=frame.family+' '+frame.tech,km=frame.km.round(5))
    result=held.assign(km=held.km.round(5)).merge(road,on=['layer','km'],validate='many_to_one')
    result=result.dropna(subset=['raw_trial_dbm','dbm','pred'])
    return dict(n=len(result),v3=metrics(result.dbm,result.pred),
                v5=metrics(result.dbm,result.raw_trial_dbm))

def handset():
    path=FIELD/'trips.sqlite'
    if not path.exists(): return pd.DataFrame(columns=['route'])
    with sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=5) as db:
        return pd.read_sql_query('''SELECT route,layer,km,day,avg(pred) pred,avg(dbm) dbm
            FROM observations WHERE held=1 GROUP BY route,layer,km,day
            ORDER BY route,layer,km,day''',db)

def summarize(frame):
    # Every available technology must agree, with evidence for all four operators.
    flags=[]
    for op in OPS:
        subset=frame[frame.family==op]
        valid=subset.groupby('km').risk.agg(lambda x: bool(len(x) and x.all()))
        flags.append(valid.rename(op))
    votes=pd.concat(flags,axis=1).reindex(columns=OPS).eq(True)
    km=votes.index.to_numpy(float)
    allrisk=votes.all(axis=1).to_numpy()
    anyrisk=votes.any(axis=1).to_numpy()
    def spans(mask):
        edges=np.flatnonzero(np.diff(np.r_[False,mask[:-1]&mask[1:],False]))
        return [(float(km[a]),float(km[b])) for a,b in edges.reshape(-1,2)]
    zones=spans(allrisk)
    return dict(length=float(km[-1]),anyWeakKm=sum(b-a for a,b in spans(anyrisk)),
        allWeakKm=sum(b-a for a,b in zones),zones=zones,repeatMatches=int(frame.repeat.sum()),
        modelFlags=int(frame.trial.sum()),observedFlags=int(frame.observed.sum()),
        mapPoints=int(frame.operator_mask.notna().sum()),
        mapDisagreements=int(((frame.operator_mask==1)&(frame.observed|frame.repeat)).sum()),
        supported=int(frame.trial_dbm.notna().sum()),points=len(frame))

def run(snap,remote,sig,held):
    src=V4/snap['folder']
    dest=Path(tempfile.mkdtemp(dir=ROOT,prefix='run-'))
    df=pd.read_parquet(src/'dataset.parquet')
    X=np.load(src/'features.npy')
    gaps=pd.read_csv(GAPS) if GAPS.exists() else pd.DataFrame()
    roads={}
    for k,info in snap['routes'].items():
        r=pd.read_csv(RADIO/remote['folder']/(k+'.csv'))
        pts=r.drop_duplicates('km').sort_values('km')[['km','lat','lng']].copy()
        # Route exports round coordinates. Recover exact positions from route geometry.
        from route_pilot import route
        km,lat,lng=route(output=folder(k))
        ll=np.c_[lat,lng]
        if len(pts)!=len(km) or not np.allclose(pts[['lat','lng']],ll,atol=.00001,rtol=0):
            raise ValueError('Route changed')
        old=pd.read_csv(folder(k)/'v3'/info['version']/'predictions.csv')
        risk=pd.read_csv(src/('risk-'+k+'.csv'))
        roads[k]=(km,ll,terrain(ll),old,risk)
    rows={k:[] for k in roads}
    reports={}
    national=[]
    for (op,t),d in df.groupby(['family','tech']):
        name=op+' '+t
        path=src/(op+'-'+t+'.joblib')
        if not path.exists(): continue
        status('Training '+name,done=len(reports),total=len(snap['layers']))
        base,_,idx=joblib.load(path)
        y=d.dbm.to_numpy()
        test=(d.role=='test').to_numpy()
        cal=(d.role=='calibration').to_numpy()
        if not (d.role.to_numpy()[idx]=='train').all(): raise ValueError('Invalid split')
        ll=np.vstack([d[['lat','lng']].to_numpy(),*[v[1] for v in roads.values()]])
        radio,cache=context(op,t,ll)
        x=np.c_[X[d.index],radio[:len(d)]]
        model=fit(x,y,idx,36)
        p,dist=predict(model,x)
        b,_=predict(base,X[d.index])
        limits=calibrate(y[cal],p[cal],dist[cal])
        previous=detector(x,y,idx,cal,p)
        _,original=detect(previous,x,p)
        # Apples-to-apples check at the previous calibration false alarm rate.
        safe=cal&(y>=-110)
        prior_cap=float(original[safe].mean()) if safe.any() else 0.
        matched=upgrade(previous,x,y,cal,p,prior_cap)
        _,matched_flag=detect(matched,x,p)
        det=upgrade(previous,x,y,cal,p)
        prob,flag=detect(det,x,p)
        check=score(y[test],p[test],flag[test])
        before=score(y[test],b[test],b[test]< -110)
        report=dict(test=check,matched=score(y[test],p[test],matched_flag[test]),previous=score(y[test],p[test],original[test]),baseline=before,passTargets=passes(check,before),cache=cache,
            threshold=det[2],blend=det[3] if len(det)==4 else None,train=len(idx),calibration=int(cal.sum()),sources={})
        for source in ['IDT','UDT']:
            mask=test&(d.source.to_numpy()==source)
            report['sources'][source]=score(y[mask],p[mask],flag[mask])
        reports[name]=report
        confidence=reliability(y,p,dist,cal)
        national.append(d.loc[test,['lat','lng','family','tech','source','dbm']].assign(
            trial_dbm=p[test],previous_alert=original[test],matched_alert=matched_flag[test],weak_alert=flag[test],weak_probability=prob[test],
            observed_weak=y[test]< -110,support_km=dist[test]))
        joblib.dump((model,det,limits,confidence),dest/path.name,compress=2)
        offset=len(d)
        for key,(km,coords,road,old,risks) in roads.items():
            z=np.c_[road,radio[offset:offset+len(km)]]
            offset+=len(km)
            pred,support=predict(model,z)
            radius=score_bands(limits,support)
            probability,alert=detect(det,z,pred)
            supported=(support<=5)&(road[:,4]==0)&(z[:,5+8]==1)&(radius<=15)
            precision=np.array([confidence.get(int(i),np.nan) for i in ranges(support)*3+bands(pred)])
            trial=supported&alert
            # Survey candidates only. A noisy regression cannot certify a dead zone.
            review=alert&(support<=5)&(road[:,4]==0)&(z[:,5+8]==1)&~supported
            def select(data):
                return data[(data.family==op)&(data.tech==t)]
            obs=select(risks)
            measured=obs[(obs.weak_rows>0)|obs.short_spell]
            seen=np.isin(km.round(5),measured.km.round(5))
            prior=select(old).copy()
            prior['km']=prior.km.round(5)
            mask=prior.drop_duplicates('km').set_index('km').operator_mask.reindex(km.round(5)).to_numpy()
            repeat=np.zeros(len(km),bool)
            if len(gaps):
                events=gaps[(gaps.operator==op)&(gaps.evidence=='repeat')]
                if len(events):
                    ds,at=cKDTree(road[:,:2]).query(events[['center_lat','center_lng']].to_numpy()*STRIDE)
                    repeat[at[ds<=.15]]=True
            rows[key].append(pd.DataFrame(dict(km=km,lat=coords[:,0],lng=coords[:,1],family=op,
                tech=t,operator_mask=mask,review_only=review&~seen&~repeat,observed=seen,repeat=repeat,trial=trial,
                risk=seen|repeat|trial,raw_trial_dbm=pred,band_precision=precision,
                trial_dbm=np.where(supported,pred,np.nan),
                error90_db=np.where(supported,radius,np.nan),weak_probability=np.where(supported,probability,np.nan),
                support_km=support,pass_targets=report['passTargets'])))
    audit=pd.concat(national)
    audit.to_parquet(dest/'validation.parquet',index=False,compression='zstd')
    routes={}
    for k,parts in rows.items():
        if not parts: continue
        frame=pd.concat(parts)
        routes[k]=summarize(frame)
        routes[k]['review']=int(frame.review_only.sum())
        routes[k]['handset']=paired(frame,held[held.route==k])
        frame.to_csv(dest/(k+'.csv'),index=False,float_format='%.6f')
    if read(V4/'current.json')['folder']!=snap['folder'] or read(RADIO/'current.json')['folder']!=remote['folder']:
        status('New inputs pending')
        return
    prev=read(ROOT/'current.json')
    result=dict(matchedMissed=int((audit.observed_weak&~audit.matched_alert).sum()),
        matchedAlarms=int((~audit.observed_weak&audit.matched_alert).sum()),
        previousMissed=int((audit.observed_weak&~audit.previous_alert).sum()),
        previousAlarms=int((~audit.observed_weak&audit.previous_alert).sum()),
        alarms=int((~audit.observed_weak&audit.weak_alert).sum()),validation=len(audit),weak=int(audit.observed_weak.sum()),
        missed=int((audit.observed_weak&~audit.weak_alert).sum()),folder=dest.name,v4=snap['folder'],radio=remote['folder'],signature=sig,
        at=time.time(),runs=prev.get('runs',0)+1,layers=reports,routes=routes,sources=snap['sources'])
    write(dest/'summary.json',result)
    write(ROOT/'current.json',result)
    for p in ROOT.glob('run-*'):
        if p.name not in [dest.name,prev.get('folder')] and (p/'summary.json').exists(): shutil.rmtree(p)

def cycle():
    s,r=read(V4/'current.json'),read(RADIO/'current.json')
    if not s or not r or r['v4']!=s['folder']:
        status('Waiting for matching V4 and propagation data')
        return
    held=handset()
    sig=hashlib.sha256(Path(__file__).read_bytes()+pd.util.hash_pandas_object(held).values.tobytes()+r['folder'].encode()+
        (GAPS.read_bytes() if GAPS.exists() else b'')).hexdigest()
    if read(ROOT/'current.json').get('signature')!=sig: run(s,r,sig,held)
    status('Watching')

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'stop').exists() and not (V4/'stop').exists():
            try: cycle()
            except Exception as e:
                traceback.print_exc()
                status('Retry pending',error=type(e).__name__)
            time.sleep(60)

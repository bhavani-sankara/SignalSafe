"""V4 national forests with local residual correction and spatial error calibration."""
import numpy as np
from scipy.spatial import cKDTree
from sklearn.ensemble import ExtraTreesRegressor

def metrics(y,p):
    y,p=np.asarray(y),np.asarray(p)
    if not len(y): return dict(n=0)
    err=abs(y-p)
    weak=y< -110
    bad=int(np.sum(weak&(p>=-110)))
    recall=1-bad/weak.sum() if weak.any() else None
    bal=(recall+np.mean(p[~weak]>=-110))/2 if weak.any() and (~weak).any() else None
    return dict(n=len(y),mae=round(float(err.mean()),3),rmse=round(float(np.sqrt(np.mean(err**2))),3),
        p90=round(float(np.percentile(err,90)),3),weak=int(weak.sum()),falseSafe=bad,
        recall=None if recall is None else round(float(recall),3),
        balanced=None if bal is None else round(float(bal),3))

def separated(X,train,test):
    idx=np.flatnonzero(train)
    if np.any(test):
        idx=idx[cKDTree(X[test,:2]).query(X[idx,:2])[0]>=.25]
    return idx

def fit(X,y,idx,trees=48):
    base=X[idx]
    forest=ExtraTreesRegressor(n_estimators=trees,max_depth=20,min_samples_leaf=5,
        max_features=.85,n_jobs=2,random_state=471).fit(base,y[idx])
    return forest,base[:,:2],y[idx]-forest.predict(base)

def predict(model,X):
    forest,points,residual=model
    dist,near=cKDTree(points).query(X[:,:2],k=6)
    w=np.exp(-dist/1.5)/np.maximum(.1,dist)**2
    adjust=(w*residual[near]).sum(axis=1)/np.maximum(w.sum(axis=1),1e-12)
    return np.round(np.clip(forest.predict(X)+adjust*np.exp(-dist[:,0]/2),-150,-30),1),dist[:,0]

def ranges(dist):
    return np.searchsorted([.5,1.,2.,5.,10.,25.],dist)

def calibrate(y,p,dist):
    bands={}
    for k in range(7):
        e=np.sort(abs(y-p)[ranges(dist)==k])
        if len(e)>=30:
            bands[k]=float(e[int(np.ceil(.9*(len(e)+1)))-1])
    return bands

def score_bands(bands,dist):
    return np.array([bands.get(k,np.nan) for k in ranges(dist)])

def benchmark(X,y,train,test):
    idx=separated(X,train,test)
    if len(idx)<30 or not test.any(): return dict(n=0)
    pred,_=predict(fit(X,y,idx,24),X[test])
    return metrics(y[test],pred)

def train(d,X,y):
    train=(d.role=='train').to_numpy()
    test=(d.role=='test').to_numpy()
    cal=(d.role=='calibration').to_numpy()
    is_idt=(d.source=='IDT').to_numpy()
    idx=separated(X,train,~train)
    report=dict(train=len(idx),test=int(test.sum()),calibration=int(cal.sum()))
    if len(idx)<50 or not test.any() or not cal.any(): return None,report
    model=fit(X,y,idx)
    p,distance=predict(model,X)
    bands=calibrate(y[cal],p[cal],distance[cal])
    radii=score_bands(bands,distance)
    known=test&np.isfinite(radii)
    report.update(spatial=metrics(y[test],p[test]),calibrated=int(known.sum()),
        coverage=round(float(np.mean(abs(y[known]-p[known])<=radii[known])),3) if known.any() else None,
        temporal=benchmark(X,y,train&is_idt&d.day.str.startswith('2025',na=False).to_numpy(bool),
                           test&is_idt&d.day.str.startswith('2026',na=False).to_numpy(bool)),
        idtToUdt=benchmark(X,y,train&is_idt,test&~is_idt),
        udtToIdt=benchmark(X,y,train&~is_idt,test&is_idt))
    return (model,bands,idx),report

def hide_roads(X,y,idx,road,km,matched):
    # Select a data-rich contiguous stretch for each length using counts only.
    trials={}
    for length in (1,5,10,25,50):
        if not len(matched) or km[-1]<length: continue
        counts=np.bincount(matched,minlength=len(km))
        windows=np.convolve(counts,np.ones(length*4,dtype=int),mode='valid')
        starts=[]
        for start in np.argsort(-windows[:max(1,int((km[-1]-length)*4)+1)]):
            if not windows[start]: break
            if all(abs(start-prev)>=length*4 for prev in starts):
                starts.append(int(start))
            if len(starts)==4: break
        if not starts: continue
        test=np.logical_or.reduce([(matched>=a)&(matched<a+length*4) for a in starts])
        if not test.any(): continue
        path=np.vstack([road[a:a+length*4+1,:2] for a in starts])
        keep=idx[cKDTree(path).query(X[idx,:2])[0]>.5]
        if len(keep)<50: continue
        model=fit(X,y,keep,20)
        positions=np.unique(matched[test])
        p,distance=predict(model,road[positions])
        trials[str(length)]=dict(start=[float(km[a]) for a in starts],positions=positions,p=p,distance=distance)
    return trials

def approved(base,new,blocks,report):
    # Paired, same road points and same held-out observations.
    return bool(new['n']>=30 and blocks>=5 and new['weak']>=5 and
        new['mae']+.25<=base['mae'] and new['p90']<=base['p90'] and
        new['falseSafe']<=base['falseSafe'] and new['recall']>=.8 and
        report.get('temporal',{}).get('n',0)>=30 and report['temporal']['mae']<=10 and
        report.get('coverage') is not None and report['coverage']>=.85)

def gap_pass(score,blocks,trial):
    return bool(score['n']>=30 and blocks>=5 and score['weak']>=5 and score['mae']<=8 and
        score['p90']<=15 and score['recall']>=.9 and trial.get('n',0)>=10 and
        trial['mae']<=8 and trial['p90']<=15 and trial['falseSafe']==0)

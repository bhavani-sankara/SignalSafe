"""Additive weak signal screening. No synthetic dBm or outage labels."""
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from sklearn.ensemble import ExtraTreesClassifier

LIMIT=-110.

def counts(y,flags):
    weak=np.asarray(y)<LIMIT
    positive=np.asarray(flags,bool)
    tp=int((weak&positive).sum())
    fp=int((~weak&positive).sum())
    n=int(weak.sum())
    return dict(n=len(y),weak=n,caught=tp,missed=n-tp,falseAlarms=fp,
                recall=tp/n if n else None,precision=tp/(tp+fp) if tp+fp else None,
                fpr=fp/(len(y)-n) if len(y)>n else None)

def scores(bundle,x,p,dist):
    clf,points,weak=bundle
    # A ranking score, not a probability. No extrapolation beyond local support.
    d,j=cKDTree(points).query(x[:,:2],k=12)
    w=np.exp(-d/.6)
    local=(w*weak[j]).sum(1)/np.maximum(w.sum(1),1e-12)
    score=.45*clf.predict_proba(x)[:,1]+.25*local+.30*np.clip((-p-90)/20,0,1)
    return np.where((dist<=1)&(x[:,4]==0),score,-1.)

def threshold(y,p,s):
    weak=y<LIMIT
    base=p<LIMIT
    if weak.sum()<15 or (~weak).sum()<50: return None
    add=(~base)&(s>=0)
    order=np.argsort(-s[add])
    v=s[add][order]
    if not len(v): return None
    hit=np.cumsum(weak[add][order])
    wrong=np.arange(1,len(hit)+1)-hit
    # Limit additional alarms to 4% of non-weak calibration observations.
    valid=(wrong<=.04*(~weak).sum())&(hit>=3)&(3*hit>=wrong)&np.r_[v[1:]!=v[:-1],True]
    if not valid.any(): return None
    return float(v[np.flatnonzero(valid)[-1]])

def fit_risk(d,x,y,idx,p,dist):
    cal=(d.role=='calibration').to_numpy()
    test=(d.role=='test').to_numpy()
    weak=y[idx]<LIMIT
    base=p<LIMIT
    threshold_used=None
    bundle=None
    flags=base.copy()
    if min(weak.sum(),(~weak).sum())>=30:
        clf=ExtraTreesClassifier(n_estimators=64,class_weight='balanced',min_samples_leaf=6,
            max_depth=20,n_jobs=2,random_state=471).fit(x[idx],weak)
        bundle=(clf,x[idx,:2],weak)
        s=scores(bundle,x,p,dist)
        threshold_used=threshold(y[cal],p[cal],s[cal])
        if threshold_used is not None:
            flags|=s>=threshold_used
    old=counts(y[test],base[test])
    trial=counts(y[test],flags[test])
    # Test results decide eligibility, never tune the threshold on them.
    enabled=bool(threshold_used is not None and old['weak']>=30 and old['n']-old['weak']>=100
        and trial['caught']>old['caught'] and trial['fpr']<=old['fpr']+.04
        and trial['recall']-old['recall']>trial['fpr']-old['fpr']
        and 3*(trial['caught']-old['caught'])>=trial['falseAlarms']-old['falseAlarms'])
    active=flags if enabled else base
    misses=test&(y<LIMIT)&~base
    report=dict(before=old,trial=trial,after=counts(y[test],active[test]),enabled=enabled,
        cutoff=threshold_used,nearMiss=int((misses&(p< -105)).sum()),
        remoteMiss=int((misses&(dist>1)).sum()),
        bias=round(float(np.mean(p[misses]-y[misses])),2) if misses.any() else None)
    return (bundle,threshold_used) if enabled else None,report

def screen(detector,x,p,dist):
    base=p<LIMIT
    if detector is None: return base
    bundle,cutoff=detector
    return base|(scores(bundle,x,p,dist)>=cutoff)

def route_screen(y,p,flags,paired):
    before=counts(y,p[paired]<LIMIT)
    trial=counts(y,flags[paired])
    gain=trial['caught']-before['caught']
    cost=trial['falseAlarms']-before['falseAlarms']
    veto=cost>2*gain
    return (p<LIMIT if veto else flags),dict(before=before,trial=trial,
        after=before if veto else trial,veto=veto)

def bursts(raw):
    # Three distinct weak timestamps in a 30 second window, within one IDT bin.
    keys=['family','tech','a','b']
    d=raw.drop_duplicates(keys+['stamp']).sort_values(keys+['stamp'])
    prev=d.groupby(keys).stamp.shift(2)
    events=d[(d.stamp-prev).dt.total_seconds()<=30].copy()
    events['date']=events.stamp.dt.normalize()
    return events.groupby(keys,as_index=False).agg(first=('stamp','min'),last=('stamp','max'),
        burst_days=('date','nunique'),lat=('lat','median'),lng=('lng','median'))

def dips(data,dest,regional=False):
    from v4_data import ROOT,SOURCE,read,bins,KEY
    cache=(dest.parent if regional else ROOT)/'weak-samples'
    cache.mkdir(exist_ok=True)
    frames=[]
    for name in read(dest/'sources.json')['batches']:
        path=cache/name
        if not path.exists():
            raw=pd.read_parquet((dest.parent if regional else SOURCE)/name,columns=['family','tech','lat','lng','stamp','dbm'])
            weak=bins(raw[raw.dbm<LIMIT].copy())
            tmp=path.with_suffix('.part')
            weak.to_parquet(tmp,index=False,engine='pyarrow')
            tmp.replace(path)
        frames.append(pd.read_parquet(path))
    records=bursts(pd.concat(frames,ignore_index=True))
    typical=data[data.source=='IDT'].groupby(KEY,as_index=False).dbm.min()
    records=records.merge(typical,on=KEY,how='left').rename(columns={'dbm':'lowest_daily_median'})
    records['hidden_by_medians']=records.lowest_daily_median>=LIMIT
    records.to_csv(dest/'weak-bursts.csv',index=False,float_format='%.6f')
    return dict(total=len(records),hidden=int(records.hidden_by_medians.sum()),
                repeated=int((records.burst_days>1).sum()))

def evidence(data,dest):
    # Separate mixed networks, multi-day IDT and agreement across sources.
    d=data.assign(weak=data.dbm<LIMIT,idt=(data.source=='IDT')&(data.dbm<LIMIT),
        udt=(data.source=='UDT')&(data.dbm<LIMIT))
    a=d.groupby(['family','tech','a','b'],as_index=False).agg(lat=('lat','median'),lng=('lng','median'),
        idt_days=('idt','sum'),udt_cells=('udt','sum'),weak=('weak','sum'),total=('weak','size'),
        median_dbm=('dbm','median'))
    a=a[a.weak>0].copy()
    a['evidence']=np.select([a.weak<a.total,(a.idt_days>0)&(a.udt_cells>0),a.idt_days>=2],
        ['Mixed readings','IDT and UDT','Multiple IDT days'],default='Single source')
    a.to_csv(dest/'risk-india.csv',index=False,float_format='%.6f')
    return {str(k):int(v) for k,v in a.evidence.value_counts().items()}

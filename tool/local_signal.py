"""Short-gap IDT interpolation. Never use UDT, map flags or predictions as targets."""
import numpy as np
from scipy.spatial import cKDTree
from v4_model import metrics
from v4_data import STRIDE

def band(x):
    return np.digitize(x,[-110,-95])

def between(x,y,q,extended=False):
    # Two distinct occupied cells must bracket the target, with consistent levels.
    out=np.full(len(q),np.nan)
    if len(x)<2 or not len(q): return out
    dist,ix=cKDTree(x[:,:2]).query(q[:,:2],k=min(6,len(x)))
    near=ix[:,0]
    a=x[near,:2]-q[:,:2]
    for j in range(1,ix.shape[1]):
        other=ix[:,j]
        b=x[other,:2]-q[:,:2]
        ok=(~np.isfinite(out))&(dist[:,j]<=(1. if extended else .5))&(dist[:,0]>=.055)
        if extended:
            # Require real anchors in opposite directions, similar terrain and
            # a third nearby observation supporting the proposed band.
            if ix.shape[1]<3: continue
            ok&=(dist[:,j]>.5)&(dist[:,2]<=1.)&(dist[:,0]<=.55)
            ok&=(a*b).sum(1)<=-.5*dist[:,0]*dist[:,j]
            ok&=np.ptp(y[ix[:,:max(3,j+1)]],axis=1)<=6
            ok&=q[:,3]<=20
        ok&=(a*b).sum(1)<=0
        # No inference through missing terrain or abrupt elevation changes.
        ok&=(q[:,4]==0)&(x[near,4]==0)&(x[other,4]==0)
        ok&=(abs(x[near,2]-q[:,2])<=20)&(abs(x[other,2]-q[:,2])<=20)
        ok&=q[:,3]<=30
        ok&=(np.abs(y[near]-y[other])<=8)&(band(y[near])==band(y[other]))
        # Veto any closer contradictory cell.
        ok&=(np.ptp(y[ix[:,:j+1]],axis=1)<=8)
        w=dist[:,0]/np.maximum(1e-9,dist[:,0]+dist[:,j])
        out[ok]=(y[near]*(1-w)+y[other]*w)[ok]
    return out

def validate(d,extended=False,prepared=None):
    from v4_data import terrain
    d=d.groupby(['a','b'],as_index=False).agg(lat=('lat','median'),lng=('lng','median'),dbm=('dbm','median'))
    x=terrain(d[['lat','lng']].to_numpy()) if prepared is None else prepared
    y=d.dbm.to_numpy()
    # One permanent fold per occupied 250 m cell, across every date.
    fold=((d.a.to_numpy()*73856093)^(d.b.to_numpy()*19349663))%5
    train=fold>=2
    p=np.full(len(y),np.nan)
    p[~train]=between(x[train],y[train],x[~train],extended)
    if extended:
        p[~train]=np.where(np.isfinite(between(x[train],y[train],x[~train])),np.nan,p[~train])
    cal=(fold==0)&np.isfinite(p)
    test=(fold==1)&np.isfinite(p)
    stats={}
    for k in range(3):
        sub=cal&(band(p)==k)
        err=np.sort(abs(y[sub]-p[sub]))
        radius=float(err[int(np.ceil(.9*(len(err)+1)))-1]) if len(err)>=30 else None
        valid=test&(band(p)==k)
        if radius is not None:
            valid&=np.minimum(abs(p+110),abs(p+95))>radius
        else: valid[:]=False
        score=metrics(y[valid],p[valid])
        blocks=len(np.unique(np.floor(x[valid,:2]/2),axis=0))
        precision=float((band(y[valid])==k).mean()) if valid.any() else 0.
        passed=bool(score['n']>=30 and blocks>=5 and radius<=15 and precision>=.85
                    and score['mae']<=8 and score['p90']<=15 and score['falseSafe']==0)
        stats[k]=dict(**score,radius=radius,precision=precision,blocks=blocks,passed=passed,calibration=len(err))
    return stats,x,y

if __name__=='__main__':
    from v4_data import ROOT,read,pd
    df=pd.read_parquet(ROOT/read(ROOT/'current.json')['folder']/'dataset.parquet')
    for key,d in df[df.source=='IDT'].groupby(['family','tech']):
        stats,x,y=validate(d)
        print(key,[(v['n'],round(v['radius'] or 0,1),v.get('falseSafe'),round(v['precision'],2),v['passed']) for v in stats.values()])

def build_local(src):
    from v4_data import pd
    df=pd.read_parquet(src/'dataset.parquet')
    roads={}
    report=dict(layers={},extended={},routes={},extra={},snapshot=src.name)
    from india_roads import ROOT,SHAPE,candidates
    index=ROOT/'roads.bits'
    if index.exists() and (ROOT/'roads.json').exists():
        roadmap=np.memmap(index,mode='r',dtype='uint8',shape=SHAPE)
        anchors=df.loc[df.source=='IDT',['lat','lng']].drop_duplicates().to_numpy()
        roads['india']=candidates(anchors,roadmap)
        report.update(roadCells=len(roads['india'][0]),roadVersion=index.stat().st_mtime_ns)
        report['routes']['india']={}
        report['extra']['india']={}
    selected={}
    national=set()
    for (op,t),d in df[df.source=='IDT'].groupby(['family','tech']):
        name=op+' '+t
        stats,x,y=validate(d)
        report['layers'][name]=stats
        extension,_,_=validate(d,extended=True,prepared=x)
        report['extended'][name]=extension
        # Refit on the full reference set only after scoring hidden cells.
        for key,(lat,lng,q) in roads.items():
            p=between(x,y,q)
            ok=np.zeros(len(p),bool)
            for k,s in stats.items():
                if s['passed']:
                    ok|=(band(p)==k)&(np.minimum(abs(p+110),abs(p+95))>s['radius'])
            more=between(x,y,q,extended=True)
            additional=np.zeros(len(p),bool)
            for k,s in extension.items():
                if s['passed']:
                    additional|=(band(more)==k)&(np.minimum(abs(more+110),abs(more+95))>s['radius'])
            additional&=~np.isfinite(p)
            p[additional]=more[additional]
            ok|=additional
            # Any nearby contradictory weak observation vetoes a positive estimate.
            weak=df[(df.family==op)&(df.dbm< -110)]
            if len(weak):
                dist=cKDTree(weak[['lat','lng']].to_numpy()*STRIDE).query(q[:,:2])[0]
                ok&=(p< -110)|(dist>.375)
            report['routes'][key][name]=int(ok.sum())
            report['extra'][key][name]=int((ok&additional).sum())
            for i in np.flatnonzero(ok):
                point=(float(lat[i]),float(lng[i]),op)
                if key=='india': national.add(point)
                selected[point]=min(selected.get(point,0.),float(p[i]))
    if 'india' in roads:
        report['nationalPoints']=len(national)
    return [(*pt,v) for pt,v in selected.items()],report

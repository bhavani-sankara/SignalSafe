"""Evaluate a propagation-aware V4 extension on the identical held-out blocks."""
import time,sys,hashlib,traceback,tempfile,shutil
from pathlib import Path
import numpy as np
import pandas as pd
import joblib
import remote_radio
import tower_features as tf
from scipy.spatial import cKDTree
from remote_radio import ROOT,COLUMNS,features,sites
from v4_data import ROOT as V4,read,write,folder,terrain,STRIDE
from v4_model import fit,predict,metrics,calibrate,score_bands
from route_pilot import route

def status(phase,**fields):
    write(ROOT/'status.json',dict(phase=phase,at=time.time(),**fields))

def cached(ll,op,tech,towers,revision):
    path=ROOT/(op+tech+'-'+revision+'.parquet')
    index=pd.MultiIndex.from_arrays(np.round(ll*1e6).astype('int64').T,names=['y','x'])
    old=pd.read_parquet(path) if path.exists() else pd.DataFrame(columns=COLUMNS,index=index[:0],dtype=float)
    new=index.unique().difference(old.index)
    if len(new):
        values=features(new.to_frame(index=False).to_numpy()/1e6,towers,op,tech)
        old=pd.concat([old,pd.DataFrame(values,index=new,columns=COLUMNS)])
        tmp=path.with_suffix('.part')
        old.to_parquet(tmp,engine='pyarrow')
        tmp.replace(path)
    return old.loc[index].to_numpy(dtype=float)

def remote_mask(dist,f):
    return (dist>1)&(dist<=25)&(f[:,8]==1)

def choose(y,base,candidate):
    # Learn the blend only on calibration data, penalising optimistic mistakes.
    if len(y)<30: return 0.
    def cost(w):
        p=np.round(base+w*(candidate-base),1)
        return float(abs(p-y).mean()+5*((p>=-110)&(y< -110)).mean())
    return min([0.,.25,.5,.75,1.],key=cost)

def compare(y,b,p):
    return dict(v4=metrics(y,b),radio=metrics(y,p))

def better(pair):
    b,a=pair['v4'],pair['radio']
    return bool(a['n']>=50 and a['weak']>=5 and a['mae']+.1<=b['mae']
                and a['p90']<=b['p90'] and a['falseSafe']<=b['falseSafe'])

def fit_layer(d,x,f,model,y,idx):
    ext=np.c_[x,f]
    radio=fit(ext,y,idx)
    b,dist=predict(model,x)
    c,_=predict(radio,ext)
    remote=remote_mask(dist,f)
    cal=(d.role=='calibration').to_numpy()&remote
    test=(d.role=='test').to_numpy()&remote
    w=choose(y[cal],b[cal],c[cal])
    p=np.round(b+w*(c-b),1)
    bands=calibrate(y[cal],p[cal],dist[cal])
    scores=compare(y[test],b[test],p[test])
    scores['candidate']=metrics(y[test],c[test])
    scores['weight']=w
    scores['active']=bool(w and better(scores))
    scores['missing']=int(((d.role=='test').to_numpy()&(dist>1)&~remote).sum())
    scores['wooded']=compare(y[test&(f[:,5]>.2)],b[test&(f[:,5]>.2)],p[test&(f[:,5]>.2)])
    scores['blocked']=compare(y[test&(f[:,3]>6)],b[test&(f[:,3]>6)],p[test&(f[:,3]>6)])
    scores['calibration']=int(cal.sum())
    return radio,bands,scores

def road_result(layer,d,x,y,model,radio,bands,stats,km,ll,road,f):
    b,dist=predict(model,road)
    c,_=predict(radio,np.c_[road,f])
    p=np.round(b+stats['weight']*(c-b),1)
    radius=score_bands(bands,dist)
    remote=remote_mask(dist,f)
    nearby,nearest=cKDTree(road[:,:2]).query(x[:,:2])
    mask=(d.role=='test').to_numpy()&(nearby<=.15)&remote[nearest]
    grouped=pd.Series(y[mask],index=nearest[mask]).groupby(level=0).median()
    pos=grouped.index.to_numpy(dtype=int)
    pair=compare(grouped.to_numpy(),b[pos],p[pos])
    worse=len(pos)>0 and (pair['radio']['falseSafe']>pair['v4']['falseSafe'] or pair['radio']['mae']>pair['v4']['mae'])
    # Exploratory only. Never substitute a remote estimate for verified coverage.
    selected=remote&np.isfinite(radius)&stats['active']&(not worse)
    def length(mask):
        return round(float(np.diff(km)[mask[:-1]&mask[1:]].sum()),2)
    out=dict(**pair,remote=length(dist>1),profile=length(remote),selected=length(selected),
        forest=length(remote&(f[:,5]>.2)),obstructed=length(remote&(f[:,3]>6)),
        veto=bool(worse),lteProxy=int((remote&(f[:,9]==1)).sum()))
    frame=pd.DataFrame(f[:,:len(COLUMNS)],columns=COLUMNS)
    frame=frame.assign(layer=layer,km=km,lat=ll[:,0],lng=ll[:,1],support_km=dist,
        v4_reference_dbm=np.where(remote,b,np.nan),radio_trial_dbm=np.where(remote,c,np.nan),
        selected_dbm=np.where(selected,p,np.nan),error90_db=np.where(selected,radius,np.nan),
        status=np.select([selected,remote,dist>1],['Research estimate','Trial only','Insufficient evidence'],default='Near measurements'))
    frame.loc[frame.valid_path==0,['free_space_db','diffraction_db','blocked_share','wood_path_share','wood_path_km']]=np.nan
    frame.loc[frame.tower_km>=25,'tower_km']=np.nan
    return out,frame

def run(snap,rev,cache_key,tower_info):
    src=V4/snap['folder']
    towers=sites()
    fresh=pd.read_parquet(tf.ROOT/tower_info['file']) if tower_info else None
    audit=tf.summarize(fresh,towers) if fresh is not None else {}
    dest=Path(tempfile.mkdtemp(dir=ROOT,prefix='run-'))
    df=pd.read_parquet(src/'dataset.parquet')
    # Export a separate audit after splitting. Never use lead labels for fitting.
    leads=tf.leads(df,towers)
    leads.to_csv(dest/'nr-leads.csv',index=False)
    audit['leads']={op:int(n) for op,n in leads.operator.value_counts().items()}
    X=np.load(src/'features.npy')
    roads={}
    for key in snap['routes']:
        km,lat,lon=route(output=folder(key))
        ll=np.c_[lat,lon]
        roads[key]=(km,ll,terrain(ll))
    frames={key:[] for key in roads}
    routes={key:{} for key in roads}
    layers={}
    for (op,t),d in df.groupby(['family','tech']):
        name=op+' '+t
        path=src/(op+'-'+t+'.joblib')
        if not path.exists(): continue
        status('Profiling '+name,done=len(layers),total=len(snap['layers']))
        model,_,idx=joblib.load(path)
        x,y=X[d.index],d.dbm.to_numpy()
        ll=np.vstack([d[['lat','lng']].to_numpy(),*[r[1] for r in roads.values()]])
        extra=cached(ll,op,t,towers,cache_key)
        status('Testing '+name,done=len(layers),total=len(snap['layers']))
        radio,bands,stats=fit_layer(d,x,extra[:len(d)],model,y,idx)
        combined=None
        if fresh is not None:
            combined=tf.context(ll,op,t,towers,fresh)
            trial=np.c_[extra,combined]
            new,limits,check=fit_layer(d,x,trial[:len(d)],model,y,idx)
            previous=stats['radio'] if stats['active'] else stats['v4']
            comparison=dict(v4=previous,radio=check['radio'])
            use=check['active'] and better(comparison)
            if use:
                radio,bands,stats=new,limits,check
            stats['towerCheck']=dict(before=previous,after=check['radio'],use=use)
        layers[name]=stats
        joblib.dump((radio,bands,stats),dest/path.name,compress=2)
        offset=len(d)
        for key,(km,ll,road) in roads.items():
            feature_rows=extra[offset:offset+len(ll)]
            if combined is not None:
                additional=combined[offset:offset+len(ll)]
                if use: feature_rows=np.c_[feature_rows,additional]
            routes[key][name],frame=road_result(name,d,x,y,model,radio,bands,stats,km,ll,road,feature_rows)
            if combined is not None:
                frame[tf.COLUMNS]=additional
                frame['tower_update_used']=bool(use and not routes[key][name]['veto'])
                for column in tf.COLUMNS:
                    if column.endswith('_km'): frame.loc[frame[column]>=50,column]=np.nan
                routes[key][name].update(mappedPoints=int((additional[:,0]<=1).sum()),
                    technologyPoints=int((additional[:,5]<=1).sum()))
            frames[key].append(frame)
            offset+=len(ll)
        write(dest/'layers.json',layers)
    for key,parts in frames.items():
        if parts: pd.concat(parts).to_csv(dest/(key+'.csv'),index=False,float_format='%.5f')
    if read(V4/'current.json')['folder']!=snap['folder']:
        status('New V4 snapshot pending')
        return
    prev=read(ROOT/'current.json')
    result=dict(folder=dest.name,v4=snap['folder'],revision=rev,at=time.time(),layers=layers,
                routes=routes,runs=prev.get('runs',0)+1,sites=len(towers),satellite=len(remote_radio.WORLDCOVER),
                towerRevision=tower_info.get('revision'),towerAudit=audit)
    write(dest/'summary.json',result)
    write(ROOT/'current.json',result)
    status('Watching')
    for old in ROOT.glob('run-*'):
        if old.name not in (dest.name,prev.get('folder')) and (old/'summary.json').exists():
            shutil.rmtree(old)

def watch():
    while not (ROOT/'stop').exists():
        try:
            land=read(ROOT/'land.json')
            snap=read(V4/'current.json')
            prev=read(ROOT/'current.json')
            if land.get('phase')!='Ready': status('Waiting for woodland map')
            elif not snap: status('Waiting for V4')
            else:
                remote_radio.WORLDCOVER={p.name for p in (ROOT/'worldcover').glob('*.npy')}
                code=(Path(__file__).with_name('remote_radio.py').read_bytes()+str(land['at']).encode()
                      +str(sorted(remote_radio.WORLDCOVER)).encode())
                tower_info=read(tf.ROOT/'current.json')
                rev=hashlib.sha256(code+Path(__file__).read_bytes()+Path(tf.__file__).read_bytes()
                    +tower_info.get('revision','').encode()).hexdigest()
                trees=read(ROOT/'trees.json')
                refresh=(not prev.get('satellite') or trees.get('pending')==0 or
                    len(remote_radio.WORLDCOVER)-prev.get('satellite',0)>=40 or time.time()-prev.get('at',0)>1800)
                if snap['folder']!=prev.get('v4') or tower_info.get('revision')!=prev.get('towerRevision') or (refresh and rev!=prev.get('revision')):
                    run(snap,rev,hashlib.sha256(code).hexdigest()[:12],tower_info)
                else: status('Watching')
        except Exception as e:
            traceback.print_exc()
            status('Retry pending',error=type(e).__name__)
            time.sleep(60)
        time.sleep(30)

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as f:
        f.seek(0)
        msvcrt.locking(f.fileno(),msvcrt.LK_NBLCK,1)
        watch()

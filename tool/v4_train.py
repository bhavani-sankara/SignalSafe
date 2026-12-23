"""Build an immutable nationwide training snapshot."""
import tempfile,time,shutil,traceback
from pathlib import Path
import joblib
import training_gate
from v4_data import ROOT,read,write,inputs,dataset,terrain,np
from v4_model import train,predict
from v4_risk import fit_risk,evidence,dips

def status(phase,**kwargs):
    write(ROOT/'status.json',dict(phase=phase,at=time.time(),**kwargs))

def run(sig, *, root=ROOT, region=None):
    def update(phase, **kwargs):
        write(root/'status.json',dict(phase=phase,at=time.time(),**kwargs))
    dest=Path(tempfile.mkdtemp(prefix='run-',dir=root))
    data=dataset(dest,region)
    observations=evidence(data,dest)
    update('Checking short weak spells')
    spells=dips(data,dest,regional=region is not None)
    update('Sampling terrain',rows=len(data))
    ll=data[['lat','lng']].to_numpy()
    points,inverse=np.unique(ll,axis=0,return_inverse=True)
    X=terrain(points)[inverse.ravel()]
    np.save(dest/'features.npy',X)
    layers={}
    for (op,tech),d in data.groupby(['family','tech']):
        layer=op+' '+tech
        update('Training '+layer,done=len(layers),total=data.groupby(['family','tech']).ngroups)
        fitted,report=train(d,X[d.index],d.dbm.to_numpy())
        layers[layer]=report
        if fitted:
            joblib.dump(fitted,dest/(op+'-'+tech+'.joblib'),compress=2)
            x=X[d.index]
            p,dist=predict(fitted[0],x)
            detector,report['risk']=fit_risk(d,x,d.dbm.to_numpy(),fitted[2],p,dist)
            if detector:
                joblib.dump(detector,dest/(op+'-'+tech+'-risk.joblib'),compress=2)
        write(dest/'layers.json',layers)
    previous=read(root/'current.json')
    result=dict(at=time.time(),folder=dest.name,runs=previous.get('runs',0)+1,inputs=sig,layers=layers,routes={},scope="telangana" if region else "india",
        sources={k:int(v) for k,v in data.source.value_counts().items()},rows=len(data),evidence=observations,spells=spells)
    write(dest/'manifest.json',result)
    write(root/'current.json',result)
    update('Watching')
    for p in root.glob('run-*'):
        if p.is_dir() and p.name not in [dest.name,previous.get('folder')] and (p/'manifest.json').exists():
            shutil.rmtree(p)

def check_training():
    requested=training_gate.REQUEST.exists()
    if training_gate.PAUSE.exists():
        reason=training_gate.release() if requested else 'manual pause'
        if reason:
            status('Paused' if reason=='manual pause' else 'Waiting for downloads',waiting=reason)
            return
    if (ROOT/'stop').exists():
        return
    sig=inputs()
    prev=read(ROOT/'current.json')
    before=prev.get('inputs',{})
    age=time.time()-prev.get('at',0)
    if sig['files'] and (requested or not prev or sig['code']!=before['code']
      or (sig!=before and age>=1800) or age>=86400):
        run(sig)
        if requested:
            training_gate.REQUEST.unlink(missing_ok=True)
    else: status('Watching' if prev else 'Waiting for observations')

def watch():
    while not (ROOT/'stop').exists():
        try:
            check_training()
        except Exception:
            traceback.print_exc()
            status('Retry pending')
            time.sleep(120)
        time.sleep(60)

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(parents=True,exist_ok=True)
    with (ROOT/'train.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        watch()

"""Road context estimates and warning ranks. No test labels enter selection."""
import numpy as np
from scipy.spatial import cKDTree
from signal_v5 import tune_threshold

def neighbours(km,f,y,keep,prior,weak):
    idx=np.flatnonzero(keep&np.isfinite(y))
    if len(idx)<12: return prior,weak
    # Prefer similar radio environments along the road, including the two
    # observed edges, without treating the operator footprint as a reading.
    cols=[2,3,5,6,8,9,10,11,17,18,19]
    scale=[80,20,2,8,12,.4,.4,.4,1,40,.6]
    z=np.column_stack([km/15]+[f[:,c]/s for c,s in zip(cols,scale) if c<f.shape[1]])
    dist,nearest=cKDTree(z[idx]).query(z,k=min(len(idx),24))
    ix=idx[nearest]
    weights=1/(.1+dist**2)
    weights/=weights.sum(axis=1,keepdims=True)
    residual=np.sum(weights*(y[ix]-prior[ix]),axis=1)
    vote=np.sum(weights*(y[ix]<-110),axis=1)
    confidence=1/(1+(dist[:,0]/2)**2)
    return prior+confidence*residual,weak+confidence*(vote-weak)

def calibrate_trial(raw,alt,risk,local,cal,valid):
    known=valid&np.isfinite(cal)&np.isfinite(raw)
    if known.sum()<30:
        return raw,risk,dict(weight=0.,bias=0.,riskWeight=0.,threshold=None)
    y=cal[known]
    # Shrink a layer's median error correction toward zero on small samples.
    def fit(w):
        p=raw[known]+w*(alt[known]-raw[known])
        bias=np.clip(np.median(y-p),-6,6)*len(y)/(len(y)+40)
        err=np.abs(y-p-bias)
        return (float(err.mean()+.15*np.quantile(err,.9)+.1*w),w,float(bias))
    _,w,bias=min(fit(w) for w in [0.,.25,.5,.75,1.])
    p=np.round(np.clip(raw+w*(alt-raw)+bias,-150,-30),1)
    # Preserve the same calibration false-alarm budget as the previous screen.
    def evaluate(a):
        rank=(1-a)*risk[known]+a*local[known]
        cut=tune_threshold(rank,y,p[known],cap=.15)
        warn=(rank>=cut)|(p[known]<-110)
        return (int(((y<-110)&~warn).sum()),int(((y>=-110)&warn).sum()),a,float(cut))
    _,_,a,cut=min(evaluate(a) for a in ([0.,.25,.5,.75,1.] if (y<-110).sum()>=5 else [0.]))
    return p,(1-a)*risk+a*local,dict(weight=w,bias=bias,riskWeight=a,threshold=cut)

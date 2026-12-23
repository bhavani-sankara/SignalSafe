"""Proxy radio-path features. No assumed site is labelled as a serving cell."""
from pathlib import Path
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
import rasterio
from rasterio.enums import Resampling
from study import BASE
from regional import radio_codes
from india_elevation import ROOT as DEM

ROOT=BASE/'remote'
COLUMNS=['tower_km','sites_5km','free_space_db','diffraction_db','blocked_share',
         'wood_path_share','wood_local_share','wood_path_km','valid_path','lte_proxy',
         'satellite_path_fraction','satellite_local_fraction']
WORLDCOVER=set()
SIZE=1200
def sites():
    cache=ROOT/'sites.parquet'
    if not cache.exists():
        groups=[]
        for m in (404,405):
            for d in pd.read_csv(BASE/f'cells/{m}.csv.gz',usecols=['radio','mcc','mnc','lat','long'],chunksize=100000):
                d=d[d.radio.isin(['LTE','NR'])&d.lat.between(6,38)&d.long.between(68,98)].copy()
                d['family']=(1000*d.mcc+d.mnc).map(radio_codes())
                groups.append(d[['family','radio','lat','long']].dropna())
        # Collapse co-located sectors to one approximate site.
        a=pd.concat(groups,ignore_index=True).round({'lat':4,'long':4}).drop_duplicates()
        tmp=cache.with_suffix('.part')
        a.to_parquet(tmp,index=False,engine='pyarrow')
        tmp.replace(cache)
    return pd.read_parquet(cache)

def sphere(ll):
    a,b=np.radians(ll).T
    return 6371.*np.c_[np.cos(a)*np.cos(b),np.cos(a)*np.sin(b),np.sin(a)]

def samples(ll,heights=True):
    # Read each surface once per geographic batch. Missing DEM is explicit.
    ids=np.floor(ll[:,0])*1000+np.floor(ll[:,1])
    order=np.argsort(ids)
    h=np.full(len(ll),np.nan,dtype=np.float32)
    wood=np.zeros(len(ll),dtype=np.uint8)
    satellite=np.zeros(len(ll),dtype=np.uint8)
    for ix in np.split(order,np.flatnonzero(np.diff(ids[order]))+1):
        if not len(ix): continue
        y,x=map(int,np.floor(ll[ix[0]]))
        i=((y+1-ll[ix,0])*SIZE).astype(int).clip(0,SIZE-1)
        j=((ll[ix,1]-x)*SIZE).astype(int).clip(0,SIZE-1)
        mask=ROOT/'wood'/f'{y}-{x}.npy'
        if mask.exists():
            wood[ix]=np.load(mask,mmap_mode='r')[i,j]
        yy,xx=y//3*3,x//3*3
        cover=ROOT/'worldcover'/f'{yy}-{xx}.npy'
        if cover.name in WORLDCOVER:
            u=((yy+3-ll[ix,0])*750).astype(int).clip(0,2249)
            v=((ll[ix,1]-xx)*750).astype(int).clip(0,2249)
            classes=np.load(cover,mmap_mode='r')[u,v]
            # WorldCover tree cover and mangrove classes. Zero is no data.
            valid=classes!=0
            satellite[ix[valid]]=1
            wood[ix[valid]]=np.isin(classes[valid],[10,95])
        if not heights: continue
        src=DEM/f'Copernicus_DSM_COG_10_N{y:02}_00_E{x:03}_00_DEM.tif'
        if not src.exists(): continue
        cache=ROOT/'surface'/f'{y}-{x}.npy'
        if not cache.exists():
            cache.parent.mkdir(exist_ok=True)
            tmp=cache.with_suffix('.part')
            with rasterio.open(src) as f,tmp.open('wb') as fh:
                np.save(fh,f.read(1,out_shape=(SIZE,SIZE),resampling=Resampling.nearest))
            tmp.replace(cache)
        h[ix]=np.load(cache,mmap_mode='r')[i,j]
    h[(h<=-500)|(h>=9000)]=np.nan
    return h,wood,satellite

def path_loss(h,km,mhz):
    # Free-space loss and ITU-R P.526 single knife-edge approximation at the
    # dominant obstacle. Nominal frequency, 1.5 m handset and 30 m tower.
    t=np.linspace(0,1,h.shape[1])[None,1:-1]
    length=np.maximum(km,.05)[:,None]*1000
    ray=(h[:,:1]+1.5)*(1-t)+(h[:, -1:]+30)*t
    bulge=length**2*t*(1-t)/(2*6371000*4/3)
    clearance=h[:,1:-1]+bulge-ray
    v=(clearance*np.sqrt(2/((299.792458/mhz)*length*t*(1-t)))).max(axis=1)
    loss=np.where(v<=-.78,0,np.maximum(0,6.9+20*np.arcsinh(v-.1)/np.log(10)))
    return 20*np.log10(4*np.pi*length.ravel()*mhz/299.792458),loss,(clearance>0).mean(axis=1)

def features(ll,all_sites,op,tech):
    # Use the closest known same-operator LTE position for 5G only as a
    # co-location proxy when no closer actual NR observation is available.
    s=all_sites[(all_sites.family==op)&((all_sites.radio=='LTE')|(tech=='5G'))]
    out=np.zeros((len(ll),len(COLUMNS)))
    out[:,0]=25
    if not len(s): return out
    towers=s[['lat','long']].to_numpy()
    tree=cKDTree(sphere(towers))
    dist,nearest=tree.query(sphere(ll))
    out[:,0]=np.minimum(25,dist)
    out[:,1]=tree.query_ball_point(sphere(ll),5,return_length=True)
    out[:,9]=(tech=='5G')&(s.radio.to_numpy()[nearest]=='LTE')
    offsets=np.array([(y,x) for y in range(-3,4) for x in range(-3,4) if x*x+y*y<=9])/750
    t=np.linspace(0,1,49)[None,:,None]
    order=np.argsort(ll[:,0]*100+ll[:,1])
    for start in range(0,len(ll),12000):
        ix=order[start:start+12000]
        area=ll[ix,None,:]+offsets
        _,local,source=samples(area.reshape(-1,2),False)
        out[ix,6]=local.reshape(len(ix),-1).mean(axis=1)
        out[ix,11]=source.reshape(len(ix),-1).mean(axis=1)
        ix=ix[dist[ix]<=25]
        if not len(ix): continue
        path=ll[ix,None,:]*(1-t)+towers[nearest[ix],None,:]*t
        h,w,source=samples(path.reshape(-1,2))
        out[ix,10]=source.reshape(len(ix),-1).mean(axis=1)
        h=h.reshape(len(ix),-1)
        share=w.reshape(len(ix),-1).mean(axis=1)
        valid=np.isfinite(h).all(axis=1)
        out[ix,5]=share
        out[ix,7]=share*dist[ix]
        if valid.any():
            chosen=ix[valid]
            out[chosen,2:5]=np.column_stack(path_loss(h[valid],dist[chosen],1800 if tech=='4G' else 3500))
            out[chosen,8]=1
    return out

if __name__=='__main__':
    print(sites().groupby(['family','radio']).size())

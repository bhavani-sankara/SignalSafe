"""Versioned V4 inputs. Keep undated UDT out of temporal tests."""
import hashlib,json,sqlite3,time
from pathlib import Path
import numpy as np
import pandas as pd
import rasterio
from rasterio.enums import Resampling
from study import BASE,write,folder
from india_elevation import ROOT as DEM

ROOT=BASE/'v4'
SOURCE=BASE/'operator_india/observations'
STRIDE=np.array([111.,105.])
KEY=['family','tech','a','b']
def read(p):
    for attempt in range(9):
        try:
            return json.loads(p.read_bytes())
        except FileNotFoundError:
            return {}
        except PermissionError:
            if attempt==8: raise
            time.sleep(min(.5,.025*2**attempt))

def inputs():
    files=sorted(SOURCE.glob('*.parquet'))
    return dict(files=len(files),last=read(ROOT/'survey.json').get('checked',0),
        udt=sqlite3.connect((BASE/'udt/coverage.sqlite').as_uri()+'?mode=ro',uri=True).execute('select count(*) from cells').fetchone()[0],
        code=hashlib.sha256(b''.join(p.read_bytes() for p in sorted(Path(__file__).parent.glob('v4_*.py')))).hexdigest())

def bins(d):
    d[['a','b']]=np.floor(d[['lat','lng']].to_numpy()*STRIDE*4).astype(int)
    return d

def split(a,b):
    # Entire 2 km blocks have a permanent role across sources and releases.
    bucket=((a//8)*73856093 ^ (b//8)*19349663)%10
    return np.select([bucket<2,bucket==2],['test','calibration'],default='train')

def idt(path, root=ROOT):
    cache=root/'batches'/path.name
    if not cache.exists():
        d=bins(pd.read_parquet(path,columns=['family','tech','lat','lng','dbm','stamp']).drop_duplicates())
        d['day']=d.stamp.dt.strftime('%Y-%m-%d')
        d=d.groupby(KEY+['day'],as_index=False).agg(lat=('lat','median'),lng=('lng','median'),dbm=('dbm','median'),n=('dbm','size'))
        tmp=cache.with_suffix('.tmp')
        d.to_parquet(tmp,index=False,engine='pyarrow')
        tmp.replace(cache)
    return pd.read_parquet(cache)

def dataset(dest, region=None):
    root=dest.parent if region else ROOT
    (root/'batches').mkdir(parents=True,exist_ok=True)
    frames=[]
    files=sorted(SOURCE.glob('*.parquet')) if not region else [region[0]]
    for i,path in enumerate(files):
        if i%50==0:
            write(root/'status.json',dict(phase='Preparing IDT',at=time.time(),done=i,total=len(files)))
        frames.append(idt(path,root))
    d=pd.concat(frames,ignore_index=True).groupby(KEY+['day'],as_index=False).agg(
        lat=('lat','median'),lng=('lng','median'),dbm=('dbm','median'),n=('n','sum'))
    d['source']='IDT'
    tables=[]
    for p in [BASE/'udt/coverage.sqlite',ROOT/'udt.sqlite']:
        with sqlite3.connect(p.as_uri()+'?mode=ro',uri=True,timeout=15) as db:
            tables.append(pd.read_sql_query("""select family,tech,h3,center_lat lat,center_lng lng,p50 dbm,n
                from cells where tech in ('4G','5G') and p50 between -150 and -30 and n>0
                and center_lat between 6 and 38 and center_lng between 68 and 98""",db))
    u=bins(pd.concat(tables,ignore_index=True).drop_duplicates(['family','tech','h3']))
    if region:
        u=region[1](u)
    u['source']='UDT'
    u['day']=None
    data=pd.concat([d,u],ignore_index=True)
    data['role']=split(data.a,data.b)
    data.to_parquet(dest/'dataset.parquet',index=False,compression='zstd',engine='pyarrow')
    write(dest/'sources.json',dict(batches=[p.name for p in files],idt='250 m daily medians of batch medians',udt='resolution 10 P50, date unknown'))
    return data

def terrain(ll):
    # Read downsampled elevation tiles once per batch. Explicit missing indicator.
    out=np.zeros((len(ll),3))
    out[:,2]=1
    ids=np.floor(ll[:,0])*1000+np.floor(ll[:,1])
    order=np.argsort(ids)
    for ix in np.split(order,np.flatnonzero(np.diff(ids[order]))+1):
        if not len(ix): continue
        y,x=map(int,np.floor(ll[ix[0]]))
        path=DEM/f'Copernicus_DSM_COG_10_N{y:02}_00_E{x:03}_00_DEM.tif'
        if not path.exists(): continue
        with rasterio.open(path) as f:
            h=f.read(1,out_shape=(600,600),resampling=Resampling.nearest)
        i=np.clip(((y+1-ll[ix,0])*600).astype(int),1,598)
        j=np.clip(((ll[ix,1]-x)*600).astype(int),1,598)
        profile=np.array([h[i,j],h[i-1,j],h[i+1,j],h[i,j-1],h[i,j+1]])
        ok=((profile>-500)&(profile<9000)).all(axis=0)
        out[ix[ok]]=np.c_[profile[0,ok],np.ptp(profile[:,ok],axis=0),np.zeros(ok.sum())]
    return np.c_[ll*STRIDE,out]

if __name__=='__main__':
    sub=ROOT/'initial'
    sub.mkdir(exist_ok=True)
    d=dataset(sub)
    print(d.groupby(['family','tech','source','role']).size(),flush=True)
    print(len(d),flush=True)

"""Cache only 16x overview samples of ESA WorldCover 2021 v200, CC BY 4.0."""
from concurrent.futures import ThreadPoolExecutor,as_completed
import requests,rasterio,time
import numpy as np
from study import BASE,write
from india_elevation import ROOT as DEM
ROOT=BASE/'remote'
TARGET=ROOT/'worldcover'
URL='https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{}_Map.tif'
def plan():
    cells=set()
    for p in DEM.glob('Copernicus_DSM_COG_10_N*_00_E*_00_DEM.tif'):
        a=p.stem.split('_')
        cells.add((int(a[4][1:])//3*3,int(a[6][1:])//3*3))
    return sorted(cells)

def fetch(cell):
    y,x=cell
    target=TARGET/f'{y}-{x}.npy'
    if target.exists(): return True
    url=URL.format(f'N{y:02}E{x:03}')
    def chunk(a,b):
        with requests.get(url,headers={'Range':f'bytes={a}-{b}'},timeout=(8,45),stream=True) as r:
            r.raise_for_status()
            if r.status_code!=206 or not r.headers.get('Content-Range','').startswith(f'bytes {a}-'):
                raise ValueError('Range not honoured')
            return r.content
    raw=chunk(0,65535)
    with rasterio.io.MemoryFile(raw) as f,f.open() as src:
        if src.shape!=(36000,36000) or src.overviews(1)[:4]!=[2,4,8,16] or src.bounds.left!=x or src.bounds.bottom!=y:
            raise ValueError('Unknown WorldCover layout')
        end=int(src.get_tag_item('BLOCK_OFFSET_0_0','TIFF',bidx=1,ovr=2))
    if not 0<end<12000000: raise ValueError('Unknown range')
    if end>len(raw): raw+=chunk(len(raw),end-1)
    with rasterio.io.MemoryFile(raw) as f,f.open() as src:
        a=src.read(1,out_shape=(2250,2250))
    if not np.isin(a,[0,10,20,30,40,50,60,70,80,90,95,100]).all(): raise ValueError('Class mismatch')
    with target.with_suffix('.part').open('wb') as f: np.save(f,a)
    target.with_suffix('.part').replace(target)
    return True

def run():
    TARGET.mkdir(parents=True,exist_ok=True)
    previous=None
    while not (ROOT/'stop').exists():
        tasks=plan()
        if tasks==previous:
            time.sleep(120)
            continue
        complete=0
        failed=0
        unavailable=[]
        with ThreadPoolExecutor(max_workers=3) as pool:
            todo={pool.submit(fetch,c):c for c in tasks}
            for job in as_completed(todo):
                try: complete+=int(job.result())
                except Exception as e:
                    print(todo[job],repr(e),flush=True)
                    if isinstance(e,requests.HTTPError) and e.response.status_code==404:
                        unavailable.append(todo[job])
                    else: failed+=1
                write(ROOT/'trees.json',dict(checked=complete,total=len(tasks),pending=len(tasks)-complete-len(unavailable),
                        unavailable=unavailable,errors=failed,at=time.time(),source='ESA WorldCover 2021 v200'))
        if not failed: previous=tasks
        time.sleep(1800 if failed else 120)
if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'trees.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        run()

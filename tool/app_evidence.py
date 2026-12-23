"""Compact, source-separated phone data. No handset data or route identifiers."""
import gzip, hashlib, json, math, os, re, sqlite3, struct, sys, time, traceback
from pathlib import Path
from collections import defaultdict
import numpy as np
import pandas as pd
from study import BASE, write
from operator_maps import CACHE, classify, image, check_geo, pixels
from v4_data import read

ROOT=BASE/'app_evidence'
ASSET=BASE.parents[1]/'assets/history/evidence.bin'
OPS=['airtel','bsnl','jio','vi']
V4=BASE/'v4'
RASTER=re.compile(r'(airtel|jio|vi)_.+_(4G|5G)_10_(\d+)_(\d+)\.png$')
def masks(files):
    import rasterio.features
    from rasterio.transform import from_bounds
    from rasterio.warp import transform_geom
    out={}
    def tile(x,y):
        if (x,y) not in out: out[x,y]=np.zeros((256,256),dtype='uint8')
        return out[x,y]
    for number,path in enumerate(files):
        if number%500==0:
            write(ROOT/'status.json',dict(phase='Indexing operator maps',done=number,total=len(files),at=time.time()))
        m=RASTER.fullmatch(path.name)
        if m:
            op,tech,x,y=m.groups()
            try:
                rgba=image(path.read_bytes()).reshape(-1,4)
                if not rgba[:,3].any(): continue
                a=classify(op,tech,rgba)
            except (ValueError,OSError): continue
            if (a==1).any(): tile(int(x),int(y))[a.reshape(256,256)==1]|=1<<OPS.index(op)
        elif path.name.endswith('_4g.geojson'):
            try: geo=check_geo(path.read_bytes())
            except (ValueError,KeyError,TypeError): continue
            # Centre-of-pixel inclusion at the same resolution as the rasters.
            import shapely as sh
            shapes=sh.from_geojson(json.dumps(geo))
            def project(coords):
                x,y=coords.T
                return np.c_[(x+180)/360,(1-np.arcsinh(np.tan(np.radians(y)))/np.pi)/2]*262144
            shape=sh.transform(shapes,project)
            a,b,c,d=np.floor(sh.bounds(shape)/256).astype(int)
            if not (705<=a<=c<=790 and 394<=b<=d<=495):continue
            tr=from_bounds(a*256,(d+1)*256,(c+1)*256,b*256,(c+1-a)*256,(d+1-b)*256)
            parts=sh.get_parts(sh.get_parts(shape))
            parts=parts[(~sh.is_empty(parts))&(sh.area(parts)>0)]
            if not len(parts): continue
            grid=rasterio.features.rasterize(parts,out_shape=((d+1-b)*256,(c+1-a)*256),transform=tr,dtype='uint8')
            for x in range(a,c+1):
                for y in range(b,d+1):
                    piece=grid[(y-b)*256:(y-b+1)*256,(x-a)*256:(x-a+1)*256]
                    if piece.any():tile(x,y)[:]|=piece*2
    return out

def udt():
    frames=[]
    for path in [V4/'udt.sqlite',BASE/'udt/coverage.sqlite']:
        if not path.exists(): continue
        with sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=10) as db:
            frames.append(pd.read_sql_query("""select family,h3,tech,center_lat lat,center_lng lng,p50 dbm,n
              from cells where n>0 and tech in ('4G','5G') and p50 between -150 and -30
              and center_lat between 5 and 38 and center_lng between 67 and 98""",db))
    df=pd.concat(frames).drop_duplicates(['family','tech','h3'])
    return df[df.family.isin(OPS)].groupby(['lat','lng','family'],as_index=False).dbm.max()

def footprint(lat,lng):
    """Two optional EVD1 records. Legacy readers skip layers above seven."""
    import h3
    cell=h3.latlng_to_cell(lat,lng,10)
    y,x=h3.cell_to_latlng(cell)
    if max(abs(y-lat),abs(x-lng))>0.000006:
        return b''
    vertices=h3.cell_to_boundary(cell)
    if len(vertices)!=6: return b''
    # Encode offsets relative to the rounded centre in 1e-5 degree units.
    offsets=[round(v*1e5)-round(c*1e5) for point in vertices for v,c in zip(point,(lat,lng))]
    if max(map(abs,offsets))>127: return b''
    return struct.pack('>6b2xB6b2xB',*offsets[:6],254,*offsets[6:],255)

def encode(maps,observed,terrain,stamp):
    buckets=defaultdict(bytearray)
    for source,rows in enumerate((observed,terrain)):
        if not len(rows): continue
        indices=pixels(np.asarray([(a,b) for a,b,_,_ in rows]))//256
        for (x,y),(lat,lng,op,dbm) in zip(indices,rows):
            level=3 if dbm>=-95 else 2 if dbm>=-110 else 1
            buckets[int(x),int(y)].extend(struct.pack('>IIB',round(lat*1e5),round(lng*1e5),
                source*16+OPS.index(op)*4+level))
            if source==0:
                buckets[int(x),int(y)].extend(footprint(lat,lng))
    keys=sorted(set(maps)|set(buckets))
    header=bytearray(struct.pack('>Q4sI',stamp,b'EVD1',len(keys)))
    body=bytearray()
    for x,y in keys:
        raw=maps[x,y].tobytes() if (x,y) in maps else bytes(65536)
        data=gzip.compress(raw+buckets[x,y],compresslevel=3,mtime=0)
        header.extend(struct.pack('>III',int(x)*1024+int(y),16+12*len(keys)+len(body),len(data)))
        body.extend(data)
    return header+body

def build():
    ROOT.mkdir(exist_ok=True)
    v=read(V4/'current.json')
    files=[p for p in CACHE.iterdir() if (RASTER.fullmatch(p.name) or p.name.endswith('_4g.geojson')) and time.time()-p.stat().st_mtime<30*86400]
    write(ROOT/'status.json',dict(phase='Indexing operator maps',at=time.time()))
    # The carrier cache is independent of new drive and user measurements.
    import zipfile
    cache=ROOT/'masks.zip'
    fingerprint=hashlib.sha256(str(sorted((p.name,p.stat().st_mtime_ns) for p in files)).encode()).hexdigest()
    if cache.exists() and read(ROOT/'mask-index.json').get('digest')==fingerprint:
        with zipfile.ZipFile(cache) as z:
            maps={tuple(map(int,k.split('-'))):np.frombuffer(z.read(k),dtype='uint8').reshape(256,256) for k in z.namelist()}
    else:
        maps=masks(files)
        with zipfile.ZipFile(cache.with_suffix('.tmp'),'w',zipfile.ZIP_DEFLATED,compresslevel=2) as z:
            for (x,y),mask in maps.items(): z.writestr(f'{x}-{y}',mask.tobytes())
        cache.with_suffix('.tmp').replace(cache)
        write(ROOT/'mask-index.json',dict(digest=fingerprint))
    write(ROOT/'status.json',dict(phase='Merging UDT and terrain',at=time.time()))
    points=list(udt().itertuples(index=False,name=None))
    terrain=[]
    local={}
    if v and v.get('folder'):
        from local_signal import build_local
        write(ROOT/'status.json',dict(phase='Validating short gaps',at=time.time()))
        additional,local=build_local(V4/v['folder'])
        terrain.extend(additional)
    stamp=int(time.time()*1000)
    blob=encode(maps,points,terrain,stamp)
    if not points or len(blob)>32*1024*1024-384: raise ValueError('Invalid evidence volume')
    digest=hashlib.sha256(blob[8:]).hexdigest()
    prev=read(ROOT/'current.json')
    if not ASSET.exists() or prev.get('digest')!=digest:
        tmp=ASSET.with_suffix('.tmp')
        tmp.write_bytes(blob)
        tmp.replace(ASSET)
    else: stamp=prev['version']
    result=dict(digest=digest,version=stamp,bytes=len(blob),udt=len(points),terrain=len(terrain),hexagons=True,
        maps=len(maps),scope="india",local=local,at=time.time())
    write(ROOT/'current.json',result)
    print(result,flush=True)
    return result

def publish(result):
    if result.get('scope')!='india':
        raise ValueError('Rebuild nationwide evidence before publishing')
    import requests, history_sync
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import padding
    raw=ASSET.read_bytes()
    stamp,magic,count=struct.unpack_from('>Q4sI',raw)
    assert magic==b'EVD1' and stamp==result['version']
    chunks=defaultdict(list)
    for i in range(count):
        key,start,length=struct.unpack_from('>III',raw,16+12*i)
        area=(key//1024>>3)*128+((key%1024)>>3)
        chunks[area].append((key,raw[start:start+length]))
    previous=read(ROOT/'published.json')
    token=(history_sync.checks.ROOT/'history-job.env').read_text().strip().split('=',1)[1]
    signer=history_sync.identity()
    done=0
    for area in sorted(set(chunks)|set(map(int,previous))):
        items=chunks[area]
        header=bytearray(struct.pack('>Q4sII',stamp,magic,area,len(items)))
        body=bytearray()
        for key,data in items:
            header.extend(struct.pack('>III',key,20+12*len(items)+len(body),len(data)))
            body.extend(data)
        payload=bytes(header+body)
        digest=hashlib.sha256(payload[8:]).hexdigest()
        if previous.get(str(area))!=digest:
            signature=signer.sign(payload,padding.PKCS1v15(),hashes.SHA256())
            r=requests.post(history_sync.URL.replace('coverage-history','route-evidence'),
                params={'area':area},headers={'x-job':token,'Content-Type':'application/octet-stream'},
                data=payload+signature,timeout=30,allow_redirects=False)
            if r.status_code!=204: raise ValueError('Feed HTTP '+str(r.status_code))
            previous[str(area)]=digest
            write(ROOT/'published.json',previous)
        done+=1
        write(ROOT/'status.json',dict(phase='Publishing',done=done,total=len(chunks),at=time.time()))
    write(ROOT/'status.json',dict(phase='Watching',done=done,total=len(chunks),at=time.time(),version=stamp))

def watch():
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not (ROOT/'stop').exists():
            try:
                last=read(ROOT/'current.json')
                roads=BASE/'nationwide/roads.bits'
                local=last.get('local',{})
                changed=roads.exists() and (local.get('roadVersion')!=roads.stat().st_mtime_ns
                         or local.get('snapshot')!=read(V4/'current.json').get('folder'))
                if last.get('scope')!='india' or changed or not last.get('hexagons') or 'extended' not in local or not ASSET.exists() or time.time()-last.get('at',0)>1800:
                    last=build()
                if read(ROOT/'status.json').get('version')!=last['version']: publish(last)
            except Exception as exc:
                traceback.print_exc()
                write(ROOT/'status.json',dict(phase='Retry pending',error=str(exc)[:90],at=time.time()))
            time.sleep(90)

if __name__=='__main__':
    if '--watch' in sys.argv: watch()
    else: build()

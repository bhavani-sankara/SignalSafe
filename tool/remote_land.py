"""Offline India woodland mask from OpenStreetMap, © OpenStreetMap contributors, ODbL."""
import sys,os,json,time,tempfile
from pathlib import Path
from study import BASE,write
sys.path.append(str(BASE.parents[1]/'build/india-deps'))
import osmium as osm
import shapely as sh
import numpy as np
from rasterio.features import rasterize
from rasterio.transform import from_bounds
from india_elevation import ROOT as DEM

ROOT=BASE/'remote'
def run():
    index=json.loads((BASE/'cells/osm-mobile.json').read_bytes())
    source=DEM.parent/index['source']
    out=ROOT/'wood'
    out.mkdir(exist_ok=True)
    def status(phase,**kwargs):
        write(ROOT/'land.json',dict(phase=phase,source=source.name,at=time.time(),**kwargs))
    status('Reading forest polygons')
    tag=lambda:osm.filter.TagFilter(('landuse','forest'),('natural','wood'))
    factory=osm.geom.WKBFactory()
    polygons=[]
    bad=0
    with tempfile.TemporaryDirectory(dir=DEM.parent,ignore_cleanup_errors=True) as temp:
        proc=osm.FileProcessor(str(source)).with_locations('sparse_file_array,'+str(Path(temp)/'nodes')).with_areas(tag())
        proc=proc.with_filter(osm.filter.EntityFilter(osm.osm.AREA)).with_filter(tag())
        for a in proc:
            try:
                g=sh.from_wkb(factory.create_multipolygon(a))
                if not g.is_empty: polygons.append(g)
            except (RuntimeError,ValueError,sh.errors.GEOSException): bad+=1
            if len(polygons)%5000==0: status('Reading forest polygons',polygons=len(polygons))
        del proc
        import gc
        gc.collect()
    if len(polygons)<100: raise ValueError('Insufficient map polygons')
    tree=sh.STRtree(polygons)
    tiles=0
    for y in range(6,38):
        for x in range(68,98):
            hits=tree.query(sh.box(x,y,x+1,y+1))
            if not len(hits): continue
            mask=rasterize(((polygons[i],1) for i in hits),out_shape=(1200,1200),
                           transform=from_bounds(x,y,x+1,y+1,1200,1200),dtype='uint8')
            np.save(out/f'{y}-{x}.npy',mask)
            tiles+=1
        status('Mapping forest cover',polygons=len(polygons),tiles=tiles)
    status('Ready',polygons=len(polygons),tiles=tiles,skipped=bad,license='© OpenStreetMap contributors, ODbL')

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'land.lock').open('a+b') as f:
        f.seek(0)
        msvcrt.locking(f.fileno(),msvcrt.LK_NBLCK,1)
        run()

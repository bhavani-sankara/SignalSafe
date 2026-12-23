"""Reusable 125 m road index and independent route samples from the India OSM extract."""
import json
import sys
import time
import numpy as np
from study import BASE, write
from india_mobile_sites import CACHE

ROOT = BASE/'nationwide'
REPO = BASE.parents[1]
sys.path.append(str(REPO/'build/india-deps'))
CLASSES = {
    'highway': ('motorway','trunk','primary','motorway_link','trunk_link','primary_link'),
    'regional': ('secondary','tertiary','secondary_link','tertiary_link'),
    'local': ('unclassified','residential','living_street','service','road','track'),
}
TYPES = {name:group for group,names in CLASSES.items() for name in names}
SCALE = np.array([848,888])
ORIGIN = np.array([67,5])
SHAPE = (33*888,31*848//8)

def candidates(ll, bitmap):
    """Return indexed road cells within reach of a possible 550 m anchor."""
    from scipy.ndimage import maximum_filter
    from v4_data import terrain
    x,y = np.floor((ll[:,::-1]-ORIGIN)*SCALE).astype(int).T
    groups = []
    width=bitmap.shape[1]*8
    for bottom in np.unique(np.r_[y-6,y+6]//888*888):
        if not 0 <= bottom < bitmap.shape[0]: continue
        ix = (y>=bottom-6)&(y<bottom+894)&(x>=0)&(x<width)
        near = np.zeros((900,width),dtype='uint8')
        near[y[ix]-bottom+6,x[ix]]=1
        roads = np.unpackbits(bitmap[bottom:bottom+888],axis=1,bitorder='little')
        j,i = np.nonzero(roads & maximum_filter(near,13)[6:-6])
        if len(i):
            centres = (np.c_[i,j+bottom]+.5)/SCALE+ORIGIN
            groups.append(centres[:,::-1])
    coords = np.vstack(groups) if groups else np.empty((0,2))
    return coords[:,0],coords[:,1],terrain(coords)

def source():
    return CACHE/json.loads((REPO/'assets/map/india-towers.json').read_bytes())['source']

def index_batch(rows, bitmap, samples):
    import shapely as sh
    lines = sh.from_wkb([r[2] for r in rows])
    # Include the interior of edges, even when the original way has few nodes.
    xy = sh.get_coordinates(sh.segmentize(lines, .0008))
    x,y = np.floor((xy-ORIGIN)*SCALE).astype('int32').T
    valid = (x>=0)&(x<SHAPE[1]*8)&(y>=0)&(y<SHAPE[0])
    x,y = x[valid],y[valid]
    np.bitwise_or.at(bitmap,(y,x//8),(1<<(x%8)).astype('uint8'))
    # One continuous real road per degree and road class. Selection never sees signal data.
    lengths = sh.length(lines)
    candidates = np.flatnonzero(lengths>=.025)
    starts = sh.get_coordinates(sh.get_point(lines[candidates],0))
    for i,(lon,lat) in zip(candidates,starts):
        if not (67<=lon<98 and 5<=lat<38): continue
        way,group,_ = rows[i]
        key = (int(lat),int(lon),group)
        if key not in samples or lengths[i]>samples[key][0]:
            samples[key] = (float(lengths[i]),way,rows[i][2])

def build():
    import osmium
    import shapely as sh
    path = source()
    ROOT.mkdir(exist_ok=True)
    version = [path.name,path.stat().st_size,path.stat().st_mtime_ns,1]
    manifest = ROOT/'roads.json'
    if manifest.exists() and json.loads(manifest.read_bytes())['version']==version and (ROOT/'roads.bits').exists():
        return
    bitmap = np.zeros(SHAPE,dtype='uint8')
    samples,rows = {},[]
    n = skipped = 0
    def report(phase):
        write(ROOT/'roads-status.json',dict(phase=phase,ways=n,skipped=skipped,at=time.time()))
    report('Reading OpenStreetMap nodes')
    factory = osmium.geom.WKBFactory()
    reader = (osmium.FileProcessor(str(path),osmium.osm.NODE|osmium.osm.WAY)
              .with_locations('sparse_file_array')
              .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
              .with_filter(osmium.filter.TagFilter(*[('highway',k) for k in TYPES])))
    for way in reader:
        if way.tags.get('access') in ('private','no') or way.tags.get('motor_vehicle')=='no':
            continue
        try:
            geometry = bytes.fromhex(factory.create_linestring(way))
        except (RuntimeError,osmium.InvalidLocationError):
            skipped += 1
            continue
        rows.append((way.id,TYPES[way.tags['highway']],geometry))
        n += 1
        if len(rows)>=10000:
            index_batch(rows,bitmap,samples)
            rows.clear()
            if n%100000==0: report('Indexing roads')
    if rows: index_batch(rows,bitmap,samples)
    if not samples or not bitmap.any(): raise ValueError('Empty India road extract')
    routes = [dict(way=way,kind=group,points=sh.get_coordinates(sh.from_wkb(wkb)).round(6).tolist())
              for (_,_,group),(_,way,wkb) in sorted(samples.items())]
    tmp = ROOT/'roads.tmp'
    bitmap.tofile(tmp)
    tmp.replace(ROOT/'roads.bits')
    write(manifest,dict(version=version,ways=n,skipped=skipped,routes=routes))
    report('Ready')

if __name__=='__main__':
    build()

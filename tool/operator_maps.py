"""Local comparison of coverage overlays along registered road geometries."""
import io
import json
import re
import sqlite3
import time

import numpy as np
import requests
import shapely as sh
from PIL import Image
from scipy.spatial import cKDTree

from regional import OUTPUT
from route_pilot import route
from study import BASE, write

CACHE = BASE/'operator_audit'
PLAN = OUTPUT/'v3/operators.json'
Z = 10
# GeoNames ADM1 codes to keys published in BSNL's GSM map state selector.
STATES = dict(zip('01 02 03 05 09 10 11 12 13 14 16 17 18 19 20 21 22 23 24 25 26 28 29 30 31 33 34 35 36 37 38 39 40 41 52'.split(),
    'andamanandnicobar andhrapradesh assam punjab gujarat haryana himachalpradesh jammu&kashmir kerala kerala maharashtra northeast northeast karnataka northeast odisha tamilnadu punjab rajasthan tamilnadu northeast westbengal sikkim northeast northeast maharashtra bihar madhyapradesh uttarpradesh chhattisgarh jharkhand uttarakhand telangana jammu&kashmir gujarat'.split()))


def regions(points):
    with sqlite3.connect((BASE/'places.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        low,high = points.min(axis=0)-.4,points.max(axis=0)+.4
        rows = db.execute('SELECT lat,lon,state FROM places WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?',
                          (low[0],high[0],low[1],high[1])).fetchall()
    if not rows:
        return []
    scale = np.array([111.,106.])
    tree = cKDTree(np.array([p[:2] for p in rows])*scale)
    d,idx = tree.query(points*scale)
    codes = {rows[i][2] for i in idx[d<35]}
    names = {STATES[k] for k in codes if k in STATES}
    for name,center in [('chennai',[13.08,80.27]),('kolkata',[22.57,88.36])]:
        if np.min(np.linalg.norm((points-center)*scale,axis=1))<40:
            names.add(name)
    return sorted(names)


def pixels(points,z=Z):
    lat,lon = points.T
    return np.floor(np.c_[(lon+180)/360,(1-np.arcsinh(np.tan(np.radians(lat)))/np.pi)/2]
                    *256*(1<<z)).astype(int)


def route_tiles(vertices,z=Z):
    """Intersect the original lon/lat polyline with geographic tile boundaries."""
    n = 1<<z
    line = sh.linestrings(vertices)
    west,south,east,north = line.bounds
    (left,top),(right,bottom) = pixels(np.array([[north,west],[south,east]]),z)//256
    xs = np.arange(left,right+2)*360/n-180
    ys = np.degrees(np.arctan(np.sinh(np.pi*(1-2*np.arange(top,bottom+2)/n))))
    sh.prepare(line)
    result = []
    for j in range(len(ys)-1):
        row = sh.box(xs[:-1],ys[j+1],xs[1:],ys[j])
        result.extend((int(left+i),int(top+j)) for i in np.flatnonzero(sh.intersects(line,row)))
    return result


def raster_url(f,t,x,y,vi,z=Z):
    if f=='airtel':
        return f'https://digi-api.airtel.in/arcgis/rest/services/AirtelGIS/Coverage{t.lower()}/MapServer/tile/{z}/{y}/{x}'
    if f=='jio':
        return ('https://mgis.jioconnect.com/gismobile/rest/services/Jiodotcom/'
            f'PanIndia{t}/MapServer/WMTS/tile/1.0.0/Jiodotcom_PanIndia_{t}/default/default028mm/{z}/{y}/{x}.png')
    base = vi[t.lower()]['tile_url']
    if not re.fullmatch(r'https://www\.myvi\.in/vicoverage/base/cdn/v1/dist/vi/base_[0-9_]+/'+t.lower(),base):
        raise ValueError('Unrecognized Vi layer')
    return f'{base}/{z}/{x}/{(1<<z)-1-y}.png'


def image(blob):
    with Image.open(io.BytesIO(blob)) as im:
        if im.format!='PNG' or im.size!=(256,256) or im.mode not in ('RGBA','RGB','L','LA','P','1'):
            raise ValueError('Unexpected raster format')
        rgba = np.asarray(im.convert('RGBA'))
        if im.mode=='1' and rgba[:,:,3].any():
            raise ValueError('Unknown binary mask')
        return rgba


def prepare():
    CACHE.mkdir(exist_ok=True)
    km,lat,lon = route()
    points = np.c_[lat,lon]
    geometry = json.loads((OUTPUT/'route.json').read_bytes())['routes'][0]['geometry']
    tiles = route_tiles(geometry['coordinates'])
    plan = dict(started=time.time(),z=Z,files=[],errors=[],regions=regions(points),
                scope='route',tiles=tiles)
    status = PLAN.with_name('operator_status.json')
    session = requests.Session()
    session.headers['User-Agent'] = 'SignalSafe local coverage comparison/1.0'
    blocked = set()
    vi = {}
    try:
        r = session.post('https://www.myvi.in/vicoverage/api/engine/rest/v1/rpc/get_technology_tile_map',
                         json={},timeout=15)
        r.raise_for_status()
        vi = r.json()
    except (requests.RequestException,ValueError):
        blocked.add('vi')
        plan['errors'].append('vi metadata unavailable')
    tasks = [('bsnl','4G',name,None) for name in plan['regions']]
    tasks += [(op,t,x,y) for x,y in tiles for t in ('4G','5G') for op in ('airtel','jio','vi')]
    for i,(op,t,x,y) in enumerate(tasks):
        write(status,dict(phase='Importing',index=i+1,total=len(tasks),at=time.time()))
        if op in blocked:
            continue
        try:
            if op=='bsnl':
                name = f'{x}_4g.geojson'
                url = 'https://bsnl.co.in/geojson/'+name
            else:
                url = raster_url(op,t,x,y,vi)
                version = url.split('/')[-5] if op=='vi' else 'pilot'
                name = f'{op}_{version}_{t}_{Z}_{x}_{y}.png'
            path = CACHE/name
            if not path.exists() or time.time()-path.stat().st_mtime>30*86400:
                time.sleep(1.2)
                r = session.get(url,timeout=55)
                if r.status_code in (401,403,429):
                    blocked.add(op)
                r.raise_for_status()
                if op=='bsnl':
                    check_geo(r.content)
                else:
                    image(r.content)
                tmp = path.with_suffix('.partial')
                tmp.write_bytes(r.content)
                tmp.replace(path)
            plan['files'].append(dict(op=op,tech=t,x=x,y=y,name=name,url=url))
        except (KeyError,ValueError,OSError,requests.RequestException) as exc:
            plan['errors'].append(f'{op} {t} {x} {y} {type(exc).__name__}')
    plan['finished'] = time.time()
    write(PLAN,plan)
    write(status,dict(phase='Partial' if plan['errors'] else 'Ready',at=time.time(),total=len(tasks),
                      loaded=len(plan['files']),regions=plan['regions'],scope='route',tiles=len(tiles)))
    print(OUTPUT.name,len(plan['files']),plan['errors'])


def check_geo(blob):
    data = json.loads(blob)
    if not data.get('features') or not data.get('crs',{}).get('properties',{}).get('name','').endswith('CRS84'):
        raise ValueError('Unknown coordinate reference')
    if not all(float(f['properties']['THRESHOLD'])==-110 for f in data['features']):
        raise ValueError('Unexpected BSNL threshold')
    return data


def classify(op,tech,rgba):
    """1 = painted, 0 = outside mask, NaN = unavailable or ambiguous."""
    rgb = rgba[:,:3].astype(float)
    alpha = rgba[:,3]
    out = np.full(len(alpha),np.nan)
    if op=='vi':
        # Vi's style maps black to 0 and white to -200. Transparent no-data
        # carries no numerical prediction. Do not save inferred values as RSRP.
        valid = (np.ptp(rgb,axis=1)==0)&(alpha==255)
        out[valid] = rgb[valid,0]*200/255<=110
    else:
        expected = {('airtel','4G'):(129,0,129,125),('airtel','5G'):(220,220,27,161),
                    ('jio','4G'):(128,0,128,255),('jio','5G'):(221,221,65,255)}[op,tech]
        out[alpha==0] = 0
        out[(np.abs(rgb-expected[:3]).max(axis=1)<=3)&(alpha==expected[3])] = 1
    return out


def polygon_mask(points,files):
    pts = sh.points(points[:,1],points[:,0])
    tree = sh.STRtree(pts)
    hit = np.zeros(len(pts),bool)
    for entry in files:
        data = check_geo((CACHE/entry['name']).read_bytes())
        parts = sh.get_parts(sh.get_parts(sh.from_geojson(json.dumps(data))))
        ids = np.unique(sh.STRtree(parts).query(pts)[1])
        for poly in parts[ids]:
            if not sh.is_valid(poly):
                poly = sh.make_valid(poly,method='structure',keep_collapsed=False)
            if not sh.is_empty(poly) and sh.area(poly)>0:
                hit[tree.query(poly,predicate='covers')] = True
    return hit.astype(float)


def sample(plan,op,tech,points):
    out = np.full(len(points),np.nan)
    files = [e for e in plan.get('files',[]) if (e['op'],e['tech'])==(op,tech)]
    if op=='bsnl':
        if files:
            out = polygon_mask(points,files)
            if len(files)!=len(plan['regions']):
                out[out==0] = np.nan
        return out
    px = pixels(points,plan.get('z',Z))
    for entry in files:
        mask = ((px//256)==[entry['x'],entry['y']]).all(axis=1)
        if mask.any():
            x,y = (px[mask]%256).T
            out[mask] = classify(op,tech,image((CACHE/entry['name']).read_bytes())[y,x])
    return out


def compare(values,y):
    good = np.isfinite(values)&np.isfinite(y)
    pred,truth = values[good]==1,y[good]>=-110
    tp,tn = int((pred&truth).sum()),int((~pred&~truth).sum())
    pos,neg = int(truth.sum()),int((~truth).sum())
    return dict(tested=pos+neg,tp=tp,tn=tn,fp=neg-tn,fn=pos-tp,
                accuracy=(tp+tn)/(pos+neg) if pos+neg else None,
                balanced=(tp/pos+tn/neg)/2 if pos and neg else None)


if __name__=='__main__':
    prepare()

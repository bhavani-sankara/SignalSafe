"""Register an offline test case without changing national collection order."""
import argparse
from pathlib import Path
import json
import numpy as np

from trai_india import ROOT, LAYERS, xyz
from study import PILOT, register, folder, activate
from regional import OUTPUT, configure

DATA = ROOT.parents[1] / 'india'
OUT = OUTPUT
URL = ('https://router.project-osrm.org/route/v1/driving/'
       '78.4867,17.385;78.8681,16.0726?overview=full&geometries=geojson&steps=false')


def route(step=.25, output=OUT):
    path = output/'route.json'
    if not path.exists():
        if output != folder(PILOT):
            raise FileNotFoundError(path)
        import requests
        OUT.mkdir(parents=True, exist_ok=True)
        r = requests.get(URL, timeout=45, headers={'User-Agent':'SignalSafe route model research/1.0'})
        r.raise_for_status()
        if r.json()['code'] != 'Ok':
            raise ValueError('OSRM route unavailable')
        path.write_bytes(r.content)
    road = json.loads(path.read_bytes())['routes'][0]
    lon, lat = np.array(road['geometry']['coordinates']).T
    ds = np.hypot(np.diff(lon)*np.cos(np.radians(lat[1:])),np.diff(lat))
    if not (0 < road['distance'] <= 10000000 and ds.sum()>0 and
            np.all((lat>=6)&(lat<=38)&(lon>=68)&(lon<=98))):
        raise ValueError('Invalid route geometry or distance')
    km = np.r_[0, ds.cumsum()] * (road['distance']/1000 / ds.sum())
    # Use the declared distance. Floating point drift used to duplicate
    # the last point on exact multiples of step, breaking V5 joins.
    end = road['distance']/1000
    grid = np.arange(0,end,step)
    at = np.r_[grid[(grid==0)|(grid<end-1e-5)],end]
    return at, np.interp(at,km,lat), np.interp(at,km,lon)


def register_study(key=PILOT, endpoints=('Hyderabad','Srisailam'), register_only=False):
    _, lat, lon = route(.025,folder(key))
    if not (np.isfinite(lat).all() and np.isfinite(lon).all() and
            lat.min()>=6 and lat.max()<=38 and lon.min()>=68 and lon.max()<=98):
        raise ValueError('Route outside the India download window')
    tiles = list(dict.fromkeys(xyz(y,x,15) for y,x in zip(lat,lon)))
    if not register_only:
        configure(key,lat[::10].tolist()+[lat[-1]],lon[::10].tolist()+[lon[-1]])
    register(key,' → '.join(endpoints),tiles,LAYERS,endpoints)
    if register_only:
        return
    # Historical studies are offline diagnostics only. Never schedule downloads here.


def fetch_route(key, coords):
    """Fetch a driving route once. Never replace a saved study's geometry."""
    import requests
    path = folder(key)/'route.json'
    if path.exists() or key == PILOT:
        raise ValueError('Use a new study ID for new coordinates')
    a,b,c,d = coords
    if not (6<=a<=38 and 6<=c<=38 and 68<=b<=98 and 68<=d<=98) or (a,b)==(c,d):
        raise ValueError('Expected two distinct latitude/longitude pairs in India')
    url = f'https://router.project-osrm.org/route/v1/driving/{b},{a};{d},{c}'
    response = requests.get(url,params=dict(overview='full',geometries='geojson',steps='false'),
                            timeout=45,headers={'User-Agent':'SignalSafe route model research/1.0'})
    response.raise_for_status()
    result = response.json()
    if result.get('code')!='Ok' or not result.get('routes'):
        raise ValueError('No driving route returned')
    from study import write
    write(path,result)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--id',default=PILOT)
    parser.add_argument('--endpoints',nargs=2)
    parser.add_argument('--register-only',action='store_true')
    parser.add_argument('--focus',action='store_true')
    parser.add_argument('--coords',nargs=4,type=float,metavar=('LAT1','LON1','LAT2','LON2'))
    args = parser.parse_args()
    if args.focus:
        activate(args.id)
    elif args.id != PILOT and not args.endpoints:
        parser.error('Provide --endpoints with the two place names')
    else:
        if args.coords:
            fetch_route(args.id,args.coords)
        register_study(args.id,args.endpoints or ('Hyderabad','Srisailam'),args.register_only)

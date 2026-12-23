"""Regional training configuration shared by route registration and local workers."""
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys

from study import BASE, PILOT, folder, write

REPO = BASE.parents[1]
KEY = os.environ.get('SIGNALSAFE_STUDY', PILOT)
OUTPUT = folder(KEY)
CODES_FILE = Path(__file__).parent/'regions/india_radio_codes.json'


def radio_codes():
    return {code: family for family, codes in json.loads(CODES_FILE.read_bytes()).items()
            for code in codes}


def plan(lat, lng):
    south, north = float(min(lat)), float(max(lat))
    west, east = float(min(lng)), float(max(lng))
    scale = 111.32 * math.cos(math.radians((south+north)/2))
    # 5 km for training plus margin for 250 m terrain samples and road interpolation.
    dy, dx = 5.6/111, 5.6/scale
    dem = sorted({(math.floor(y+a),math.floor(x+b)) for y,x in zip(lat,lng)
                  for a in (-dy,dy) for b in (-dx,dx)})
    return dict(bounds=[west-dx,south-dy,east+dx,north+dy],
                longitude_km=scale, buffer_km=5, elevation=dem)


def configure(key, lat, lng):
    if key == PILOT:
        return
    out = folder(key)
    digest = hashlib.sha256((out/'route.json').read_bytes()).hexdigest()
    config = plan(lat,lng)
    config.update(route_sha256=digest, id=key)
    path = out/'regional.json'
    if path.exists() and json.loads(path.read_bytes())['route_sha256'] != digest:
        raise ValueError('Route geometry changed. Use a new study ID.')
    write(path,config)


def start(script, args, logs, key=None):
    logs.mkdir(parents=True,exist_ok=True)
    env = dict(os.environ, PYTHONPATH=str(REPO/'build/trai/deps'))
    env.pop('SIGNALSAFE_STUDY', None)
    if key is not None:
        env['SIGNALSAFE_STUDY'] = key
    with (logs/'regional.log').open('ab') as log:
        return subprocess.Popen([sys.executable,'-u',f'tool/{script}.py',*args],cwd=REPO,
            stdin=subprocess.DEVNULL,stdout=log,stderr=log,env=env,
            creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0)).pid


def launch(key):
    """Resume only missing workers. File locks also guard against concurrent starts."""
    from live_dashboard import workers, DEM, TRAI
    active = workers()
    if 'trai_india' not in active and not (TRAI/'pause').exists():
        start('trai_india',['run'],TRAI)
    if 'india_elevation' not in active and not (DEM/'pause').exists():
        start('india_elevation',['run'],DEM)
    logs = folder(key)/'refresh'
    if not (logs/'stop').exists():
        print('Route watcher launch PID',start('watch_route_pilot',['watch'],logs,key))
    if 'live_dashboard' not in active:
        start('live_dashboard',[],BASE/'model')


if __name__ == '__main__':
    for config in sorted((BASE/'studies').glob('*/regional.json')):
        if (config.parent/'study.json').exists() and not (config.parent/'refresh/stop').exists():
            start('watch_route_pilot',['watch'],config.parent/'refresh',config.parent.name)

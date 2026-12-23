"""Local V3 supervisor. Never starts an IDT worker or publishes to the app."""
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
import traceback

from regional import REPO, radio_codes
from study import BASE, catalog, folder, write

ROOT = BASE/'v3'
MAPS = {'Airtel':'https://www.airtel.in/wirelesscoverage/?icid=footer',
        'BSNL':'https://bsnl.co.in/coverage-map','Jio':'https://www.jio.com/selfcare/coverage-map/',
        'Vi':'https://www.myvi.in/vicoverage/'}


def read(path):
    return json.loads(path.read_bytes()) if path.is_file() else {}


def snapshot(studies,key):
    plans = [read(folder(k)/'v3/plan.json') for k,s in studies.items()
             if s.get('endpoints') and key in ('india',k)]
    result = dict(maps=MAPS,links=read(ROOT/'maps.json'),collector=read(ROOT/'collector.json'),
                  cells=read(ROOT/'cell_check.json'),ookla=read(ROOT/'ookla.json'))
    if key!='india':
        dest = folder(key)/'v3'
        result.update(current=read(dest/'current.json'),status=read(dest/'status.json'),
                      api=read(dest/'api_status.json'),imports=read(dest/'operator_status.json'))
    if not any(plans):
        return result
    with sqlite3.connect((BASE/'udt/coverage.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        for field,table in [('extra','tiles'),('regional','regional_tiles')]:
            jobs = {tuple(t) for plan in plans for t in plan.get(field,[])}
            done = sum((x,y) in jobs for x,y in db.execute('SELECT x,y FROM '+table))
            result[field] = dict(done=done,total=len(jobs)*4)
    return result


def maps():
    import requests
    data = {}
    for name,url in MAPS.items():
        try:
            r = requests.get(url,timeout=12)
            data[name] = dict(ok=r.ok and 'text/html' in r.headers.get('Content-Type',''),
                direct=bool(re.search(r'''(?:href|src)=["'][^"']+\.(?:kml|kmz|geojson|csv|gpkg)(?:[?"'])''',r.text,re.I)))
        except requests.RequestException:
            data[name] = dict(ok=False)
    write(ROOT/'maps.json',dict(checked=time.time(),pages=data))


def api_cells(key):
    # Optional public API. Never print the URL or persist the API key.
    import requests
    dest = folder(key)/'v3'
    token = os.getenv('OPENCELLID_TOKEN')
    if not token or time.time()-read(dest/'api_status.json').get('at',0)<86400:
        return
    from route_pilot import route
    _,ys,xs = route(2,folder(key))
    boxes = sorted(set((int(y*10),int(x*10)) for y,x in zip(ys,xs)))
    codes = radio_codes()
    dest.mkdir(exist_ok=True)
    state = read(dest/'api_cells.json')
    sites = state.get('sites',[])
    offset = state.get('offset',0)
    index = state.get('index',0)
    phase = 'Partial'
    for _ in range(40):
        if index>=len(boxes):
            phase = 'Checked'
            break
        a,b = boxes[index]
        try:
            time.sleep(1.5)
            response = requests.get('https://opencellid.org/cell/getInArea',params=dict(
                key=token,BBOX=f'{a/10},{b/10},{(a+1)/10},{(b+1)/10}',format='json',
                limit=50,offset=offset),timeout=25,allow_redirects=False)
            response.raise_for_status()
            rows = response.json()['cells']
            for cell in rows:
                family = codes.get(1000*int(cell['mcc'])+int(cell['mnc']))
                if family and cell['radio'] in ('LTE','NR'):
                    sites.append(dict(family=family,radio=cell['radio'],lat=float(cell['lat']),lon=float(cell['lon'])))
        except Exception:
            phase = 'Retry pending'
            break
        offset += len(rows)
        if len(rows)<50:
            index += 1
            offset = 0
        write(dest/'api_cells.json',dict(index=index,offset=offset,sites=sites))
    write(dest/'api_status.json',dict(phase=phase,at=time.time(),rows=len(sites)))


def run(script,key='hyderabad-srisailam'):
    subprocess.run([sys.executable,'-u','tool/'+script+'.py'],check=True,cwd=REPO,
        env=dict(os.environ,SIGNALSAFE_STUDY=key,PYTHONPATH=str(REPO/'build/trai/deps')),timeout=2400)


def watch():
    last = {}
    while not (ROOT/'stop').exists():
        try:
            for key,info in catalog()[0].items():
                dest = folder(key)/'v3'
                if not info.get('endpoints') or (dest/'stop').exists() or (folder(key)/'refresh/stop').exists():
                    continue
                try:
                    api_cells(key)
                    # Read only cached files between monthly pilot refreshes.
                    imported = read(dest/'operator_status.json')
                    interval = 86400 if imported.get('phase')=='Partial' else 30*86400
                    if (not (dest/'operators.stop').exists() and
                            (imported.get('phase')=='Importing' or time.time()-imported.get('at',0)>interval)):
                        try:
                            run('operator_maps',key)
                        except Exception:
                            traceback.print_exc()
                            write(dest/'operator_status.json',dict(phase='Partial',at=time.time()))
                    state = snapshot({key:info},key)
                    fusion=read(folder(key)/'fusion_v2/current.json')
                    pilot=read(folder(key)/'refresh/current.json')
                    if fusion.get('version')!=pilot.get('version') and pilot.get('version'):
                        write(dest/'status.json',dict(phase='Waiting for matching V2',at=time.time()))
                        continue
                    stamp = (fusion.get('signature'),
                             read(dest/'operators.json').get('finished'),
                             state.get('regional'),state['ookla'].get('file'),
                             state['cells'].get('date'),state['api'].get('rows'),
                             (BASE/'cells/osm-mobile.json').exists())
                    if stamp!=last.get(key):
                        run('terrain_v3',key)
                        if read(dest/'status.json').get('phase')=='Watching':
                            last[key] = stamp
                except Exception:
                    traceback.print_exc()
                    write(dest/'status.json',dict(phase='Retry pending',at=time.time()))
            for script,name in [('v3_ookla','ookla'),('v3_cells','cell_check'),('maps','maps')]:
                if time.time()-read(ROOT/(name+'.json')).get('checked',0)>86400:
                    try:
                        maps() if script=='maps' else run(script)
                    except Exception:
                        traceback.print_exc()
        except Exception:
            traceback.print_exc()
        time.sleep(240)


if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'watch.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        watch()

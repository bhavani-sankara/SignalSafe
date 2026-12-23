"""Offline integration check of a second route. Does not launch collectors or touch live files."""
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

from study import BASE


def check():
    source = Path(__file__).resolve().parent
    env = dict(os.environ,SIGNALSAFE_STUDY='test-route')
    with tempfile.TemporaryDirectory() as test:
        root = Path(test)
        tool = root/'tool'
        tool.mkdir()
        for src in source.glob('*.py'):
            shutil.copyfile(src,tool/src.name)
        (tool/'regions').mkdir()
        shutil.copyfile(source/'regions/india_radio_codes.json',tool/'regions/india_radio_codes.json')
        data = root/'data/india'
        out = data/'studies/test-route'
        out.mkdir(parents=True)
        (data/'cells').mkdir()
        for code in (404,405):
            path = BASE/f'cells/{code}.csv.gz'
            shutil.copyfile(path,data/'cells'/path.name)
        trai = root/'data/trai/india'
        (trai/'points').mkdir(parents=True)
        db = sqlite3.connect(trai/'queue.sqlite')
        db.executescript('CREATE TABLE jobs(layer,z,x,y,priority,state DEFAULT "todo",UNIQUE(layer,z,x,y));')
        db.close()
        # Use only the northern portion of the cached driving route.
        road = json.loads((BASE/'model/route.json').read_bytes())['routes'][0]
        coords = road['geometry']['coordinates'][:500]
        from math import hypot
        dist = sum(hypot((x-u)*106000,(y-v)*111000) for (x,y),(u,v) in zip(coords,coords[1:]))
        (out/'route.json').write_text(json.dumps({'routes':[dict(distance=dist,geometry=dict(coordinates=coords))]}))

        def run(code):
            subprocess.run([sys.executable,'-c',code],cwd=tool,env=env,check=True)

        run("""import route_pilot as r
import requests,threading,live_dashboard as live
from unittest.mock import patch
from study import folder,write
from json import loads
route=loads((folder('test-route')/'route.json').read_bytes())
route['code']='Ok'
server=live.ThreadingHTTPServer(('127.0.0.1',0),live.Handler)
live.PORT=server.server_port
base=f'http://127.0.0.1:{live.PORT}'
url=base+'/api/routes'
headers={'Origin':base,'X-SignalSafe':'route'}
payload=dict(start=dict(name='North',lat=17.385,lon=78.4867),end=dict(name='South',lat=17.266,lon=78.476))
threading.Thread(target=server.serve_forever,daemon=True).start()
with patch.object(r,'launch') as launch,patch('requests.get') as router:
    router.return_value.json.return_value=route
    assert requests.post(url,json=payload).status_code==403
    assert requests.post(url,json={},headers=headers).status_code==400
    result=requests.post(url,json=payload,headers=headers).json()
    assert not result['existing'],result
    assert requests.post(url,json=payload,headers=headers).json()['existing']
    launch.assert_called_once_with(result['id'])
    router.assert_called_once()
server.shutdown()
server.server_close()
""")
        env['SIGNALSAFE_STUDY'] = json.loads((data/'active-study.json').read_bytes())
        out = data/'studies'/env['SIGNALSAFE_STUDY']
        run("from watch_route_pilot import run;run(True)")
        status = out/'refresh/status.json'
        assert json.loads(status.read_bytes())['result']=='waiting'
        assert not (out/'pilot.joblib').exists()
        # Replay real measurements in a fresh Parquet part to trigger training.
        run("""import pandas as pd
from route_pilot import ROOT
from study import BASE
import pyarrow as pa,pyarrow.parquet as pq
d=pd.read_csv(r'""" + str(BASE.parent/'trai/hyderabad_idt_points.csv') + """')
d['rsrp']=d.dbm.where(d.tech=='4G')
d['ssRsrp']=d.dbm.where(d.tech=='5G')
pq.write_table(pa.Table.from_pandas(d),ROOT/'points/new.parquet')
from watch_route_pilot import run
run(True)
""")
        assert json.loads(status.read_bytes())['result']=='published'
        assert (out/'pilot.joblib').exists()
        assert not (data/'model').exists()
        run("""from watch_route_pilot import refresh
assert refresh()['result']=='unchanged'
from study import catalog
assert catalog()[1].startswith('north-south-')""")
        print('Regional waiting, training, validation, publication and unchanged-input checks passed.')


if __name__ == '__main__':
    check()

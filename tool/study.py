"""Register a route or a geographic tile set for the local monitor."""
import json
import os
import time
import uuid
from pathlib import Path
import re

BASE = Path(__file__).resolve().parents[1]/'data/india'
PILOT = 'hyderabad-srisailam'


def folder(key):
    if not re.fullmatch('[a-z0-9][a-z0-9-]{0,79}', key) or key in ('india','auto'):
        raise ValueError('Use a unique lowercase route or area slug')
    return BASE/'model' if key == PILOT else BASE/'studies'/key


def write(path, obj):
    path.parent.mkdir(parents=True,exist_ok=True)
    temp = path.with_name(f'.{path.name}.{os.getpid()}.{uuid.uuid4().hex}.new')
    try:
        temp.write_text(json.dumps(obj,ensure_ascii=False),encoding='utf8')
        # OneDrive and Windows readers occasionally hold the destination open.
        for attempt in range(9):
            try:
                temp.replace(path)
                return
            except PermissionError:
                if attempt==8: raise
                time.sleep(min(.5,.025*2**attempt))
    finally:
        temp.unlink(missing_ok=True)


def register(key, name, coords, layers, endpoints=None):
    path = folder(key)/'study.json'
    cells = sorted(set(map(tuple,coords)))
    if not cells or any(not (0<=x<32768 and 0<=y<32768) for x,y in cells):
        raise ValueError('Expected zoom 15 tile coordinates')
    meta = dict(id=key,name=name,tiles=cells,layers=list(layers),endpoints=endpoints)
    if path.exists() and json.loads(path.read_bytes()) != json.loads(json.dumps(meta)):
        raise ValueError('Study ID already belongs to another selection')
    write(path,meta)
    activate(key)


def activate(key):
    if not (folder(key)/'study.json').exists():
        raise ValueError('Missing study')
    write(BASE/'active-study.json',key)


def catalog():
    paths = [folder(PILOT)/'study.json',*sorted((BASE/'studies').glob('*/study.json'))]
    studies = {}
    for path in paths:
        if path.exists():
            info = json.loads(path.read_bytes())
            if folder(info['id']) == path.parent:
                studies[info['id']] = info
    marker = BASE/'active-study.json'
    key = json.loads(marker.read_bytes()) if marker.exists() else PILOT
    return studies, key if key in studies else next(iter(studies),'india')

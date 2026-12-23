"""Resolve a dashboard submission to one local study. Never execute user-provided commands."""
import hashlib
import json
import math
import re
import threading

from study import catalog, folder, activate, write
from route_places import normalize

ADDING = threading.Lock()


def endpoint(value):
    if not isinstance(value,dict) or not isinstance(value.get('name'),str):
        raise ValueError('Choose a place from each list.')
    name = ' '.join(value['name'].split())
    if not name or len(name)>140 or any(c in name for c in '<>'):
        raise ValueError('Invalid place name.')
    lat,lon = value.get('lat'), value.get('lon')
    if (type(lat) not in (int,float) or type(lon) not in (int,float)
            or not (6<=lat<=38 and 68<=lon<=98)):
        raise ValueError('Choose coordinates inside the India study window.')
    return name,round(float(lat),6),round(float(lon),6)


def add_route(payload):
    import route_pilot
    if not isinstance(payload,dict):
        raise ValueError('Invalid route.')
    start,end = endpoint(payload.get('start')),endpoint(payload.get('end'))
    if start[1:]==end[1:]:
        raise ValueError('Pick two different locations.')
    names = [start[0],end[0]]
    coords = [*start[1:],*end[1:]]
    tag = hashlib.sha256(json.dumps(coords).encode()).hexdigest()[:14]
    slug = re.sub('[^a-z0-9]+','-',normalize('-'.join(names)))[:52].strip('-') or 'route'
    key = slug+'-'+tag
    with ADDING:
        studies,_ = catalog()
        for old,meta in studies.items():
            if not meta.get('endpoints'):
                continue
            path = folder(old)
            saved = path/'request.json'
            if saved.exists():
                if json.loads(saved.read_bytes())['coords']!=coords:
                    continue
                if not (path/'started.json').exists():
                    route_pilot.register_study(old,meta['endpoints'])
                    write(path/'started.json',dict(started=True))
                    return dict(id=old,existing=False)
            else:
                # Legacy city-centre routes predate stored request coordinates.
                if list(map(normalize,meta['endpoints']))!=list(map(normalize,names)):
                    continue
                if not (path/'route.json').exists():
                    continue
                line = json.loads((path/'route.json').read_bytes())['routes'][0]['geometry']['coordinates']
                if any(math.dist(p[1:],(pt[1],pt[0]))>.06 for p,pt in zip((start,end),(line[0],line[-1]))):
                    continue
            activate(old)
            return dict(id=old,existing=True)
        path = folder(key)
        if not (path/'route.json').exists():
            route_pilot.fetch_route(key,coords)
        write(path/'request.json',dict(coords=coords))
        route_pilot.register_study(key,names)
        write(path/'started.json',dict(started=True))
        return dict(id=key,existing=False)

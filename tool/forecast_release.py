"""Merge validated V4 road values with the existing handset releases."""
import csv,json,math,time
from study import BASE
from field_checks import cell

ROOT=BASE/'v4'

def revision():
    path=ROOT/'current.json'
    return path.stat().st_mtime_ns if path.exists() else 0

def merge(db,models,handset,root=ROOT):
    info=dict(added=0,vetoed=0,compared=0)
    path=root/'current.json'
    if not path.exists() or (root/'stop').exists() or (root/'pause-publishing').exists():
        return handset,info
    snap=json.loads(path.read_bytes())
    if not 0<=time.time()-snap['at']<=48*3600:
        return handset,info
    points={tuple(p[:4]):p[4] for p in handset}
    given=set(points)
    releases={}
    for route,path in models.items():
        report=snap['routes'].get(route)
        if not report or report['version']!=path.parent.name: continue
        passed={k for k,r in report['layers'].items() if r['passed'] and r['approved']}
        if not passed: continue
        with (root/snap['folder']/(route+'.csv')).open() as f:
            approved={(r['family']+' '+r['tech'],float(r['km'])):r for r in csv.DictReader(f)
                      if r['eligible']=='True' and r['family']+' '+r['tech'] in passed}
        # Evaluate opt-in observations that never trained V4.
        seen={}
        for layer,km,obs,pred in db.execute("""SELECT layer,km,avg(dbm),avg(pred) FROM observations
            WHERE route=? AND held=1 GROUP BY layer,km,day""",(route,)):
            if (layer,km) in approved:
                seen.setdefault((layer,km),[]).append((obs,pred))
        with path.open() as stream:
            for r in csv.DictReader(stream):
                op,tech=r['family'],r['tech']
                key=op+' '+tech,float(r['km'])
                a=approved.get(key)
                if not a: continue
                value,radius=float(a['dbm']),float(a['error90'])
                if not (-150<=value<=-30 and 0<=radius<=15 and abs(value+110)>radius): continue
                lat,lon=float(r['lat']),float(r['lng'])
                addr=(round(lat*1e5),round(lon*1e5),op,tech)
                if addr in given: continue
                checks=seen.get(key,[])
                info['compared']+=len(checks)
                if (any(value>=-110>y for y,_ in checks) or
                    sum(abs(value-y)-abs(base-y) for y,base in checks)>0 or
                    (value>=-110 and db.execute('SELECT 1 FROM gaps WHERE a=? AND b=? AND op=? LIMIT 1',
                        (*cell(lat,lon),op)).fetchone())):
                    info['vetoed']+=1
                    releases[addr]=None
                    continue
                v=round(value*10)
                if releases.get(addr,v) is not None:
                    releases[addr]=min(v,releases.get(addr,v))
    for addr,value in releases.items():
        if value is not None:
            info['added']+=1
            points[addr]=value
    return [[*addr,value] for addr,value in sorted(points.items())],info

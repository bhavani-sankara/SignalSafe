"""India-wide queue snapshots and elapsed-time estimates. No study selection."""
from contextlib import closing
from collections import Counter
import json
import sqlite3
import time
from study import BASE, write
from india_elevation import ROOT as DEM, tiles

LOG = BASE/'dashboard/collection.json'
TRAI = BASE.parent/'trai/india'
LAND = BASE/'operator_india/land.sqlite'
OPS = {'airtel':'Airtel','bsnl':'BSNL','jio':'Jio','vi':'Vi'}

def read(path, default=None):
    return json.loads(path.read_bytes()) if path.exists() else default

def connect(path):
    return closing(sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=5))

def sample(*, record=True):
    now=time.time()
    with connect(LAND) as db:
        db.execute("begin")
        land=db.execute("select x*1024+y from jobs where op='airtel' and tech='4G'").fetchall()
        maps={k:Counter() for k in OPS}
        for op,state,n in db.execute('select op,state,count(*) from jobs group by op,state'):
            maps[op][state]=n
        cooldown=dict(db.execute('select op,until_ts from cooldown'))
    with connect(TRAI/'queue.sqlite') as db:
        db.execute('begin')
        counts=Counter()
        points=0
        for state,n,p in db.execute('select state,count(*),sum(points) from jobs group by state'):
            counts[state]=n
            points+=p or 0
        until=db.execute('select max(until_ts) from cooldown').fetchone()[0] or 0
        regions=set(x for x, in land)
        done=dict(db.execute(
            "select x*1024+y,count(*) from jobs where z=10 and state in ('done','empty') group by x,y"))
        grid=[[*divmod(k,1024),done.get(k,0)] for k in sorted(regions)]
        checked=sum(row[2] for row in grid)
    survey=read(BASE/'v4/survey.json',{})
    with connect(BASE/'v4/udt.sqlite') as db:
        survey['total'],survey['checked']=db.execute('select count(*),coalesce(sum(done),0) from jobs').fetchone()
        survey['rows']=db.execute('select count(*) from cells').fetchone()[0]
    complete=counts['done']+counts['empty']
    processed=sum(sum(m.values())-m['pending'] for m in maps.values())
    catalog=DEM/'catalog-30.txt'
    plan=tiles(catalog.read_text()) if catalog.exists() else []
    elevation=sum((DEM/(name+'.tif')).exists() for _,name in plan)
    trees=read(BASE/'remote/trees.json',{})
    vegetation=len(list((BASE/'remote/worldcover').glob('*.npy')))+len(trees.get('unavailable',[]))
    state=dict(drive=complete,sweep=checked,maps=processed,user=survey.get('checked',0),
               elevation=elevation,vegetation=vegetation,
               discovered=sum(counts.values()))
    state.update({op:sum(m.values())-m['pending'] for op,m in maps.items()})
    history=read(LOG,[])
    # Discard stale measurements after a shutdown, sleep or database reset.
    if history and (not 0<=now-history[-1]['at']<=150 or
                    any(state[k]<history[-1].get(k,0) for k in ('drive','maps','sweep','user'))):
        history=[]
    history=[r for r in history if now-r['at']<=1800]
    entry=dict(at=now,**state)
    if not history or now-history[-1]['at']>=9:
        history.append(entry)
        if record:
            write(LOG,history)
    return dict(at=now,history=history,entry=entry,counts=counts,points=points,
                until=until,maps=maps,cooldown=cooldown,land=len(land),survey=survey,grid=grid,
                plan=len(plan),trees=trees)

def pace(history,entry,key):
    start=next((row for row in history if key in row),entry)
    elapsed=entry['at']-start['at']
    if elapsed<60 or key not in start: return None
    recent=next((s for s in history if s['at']>=entry['at']-300),start)
    if elapsed>=300 and entry[key]==recent[key]: return 0
    return max(0,(entry[key]-start[key])*3600/elapsed)

def progress(name,done,total,detail,rate=None,active=False,issues=0,waiting=False):
    left=max(0,total-done)
    if not total: status='No inventory'
    elif not left: status='Checked' if issues else 'Complete'
    elif not active: status='Stopped'
    elif waiting: status='Retry delay'
    elif rate==0: status='No progress'
    else: status='Collecting'
    eta=round(left*3600/rate) if status=='Collecting' and rate else None
    return dict(name=name,done=done,total=total,detail=detail,status=status,issues=issues,
                hourly=round(rate,1) if rate and status=='Collecting' else None,seconds=eta)

def group_eta(parts):
    pending=[row for row in parts if not row['total'] or row['done']<row['total']]
    if not pending or any(row['seconds'] is None for row in pending):
        return None
    return max(row['seconds'] for row in pending)

def report(running, *, snapshot=None):
    s=sample() if snapshot is None else snapshot
    e=s['entry']
    def speed(key): return pace(s['history'],e,key)
    drive='trai_india' in running
    active='india_operator_maps' in running
    waiting=s['until']>s['at']
    c=s['counts']
    rows=[progress('TRAI drive tests',e['drive'],e['discovered'],
        f"{s['points']:,} readings · {c['todo']:,} queued · {c['empty']:,} empty · {c['failed']:,} failed",
        speed('drive'),drive,c['failed'],waiting),
        progress('National grid survey',e['sweep'],8*s['land'],
        'Part of drive testing · 4 operators × 2 years per tile',speed('sweep'),drive,waiting=waiting)]
    maps=sum(s['maps'].values(),Counter())
    def mapdetail(m):
        return f"{m['cached']:,} saved · {m['unavailable']:,} unavailable · {m['review']:,} for review · {m['blocked']+m['failed']:,} blocked or failed"
    rows.append(progress('Operator coverage maps',e['maps'],sum(maps.values()),mapdetail(maps),speed('maps'),
        active,e['maps']-maps['cached'],all(s['cooldown'].get(k,0)>s['at'] for k,m in s['maps'].items() if m['pending'])))
    operators=[progress(OPS[k],sum(m.values())-m['pending'],sum(m.values()),mapdetail(m),
            speed(k),active,sum(m.values())-m['pending']-m['cached'],s['cooldown'].get(k,0)>s['at'])
            for k,m in s['maps'].items()]
    rows[-1]['seconds']=group_eta(operators)
    u=s['survey']
    rows.append(progress('TRAI user tests',e['user'],u.get('total',0),f"{u.get('rows',0):,} records · all network technologies",
                         speed('user'),'udt_india' in running,waiting=u.get('retry',0)>s['at']))
    rows.append(progress('Terrain elevation',e['elevation'],s['plan'],'Copernicus GLO-30 elevation files',speed('elevation'),'india_elevation' in running))
    trees=s['trees']
    missing=len(trees.get('unavailable',[]))
    rows.append(progress('Satellite vegetation',e['vegetation'],trees.get('total',0),
        f"ESA WorldCover · {e['vegetation']-missing} saved · {missing} unavailable",speed('vegetation'),'remote_woods' in running,missing))
    cells=read(BASE/'cells/inventory.json',[])
    files=[x for x in cells if (BASE/'cells'/x['file']).is_file()]
    n=sum(sum(x['counts'].values()) for x in files)
    rows.append(progress('Historical cell locations',len(files),2,f"{n:,} network records · 404 and 405 snapshots"))
    roads=read(BASE/'nationwide/roads-status.json',{})
    woods=read(BASE/'remote/land.json',{})
    mobile=read(BASE/'cells/osm-mobile.json',{})
    roads_ok=roads.get('phase')=='Ready' and (BASE/'nationwide/roads.bits').is_file()
    woods_ok=woods.get('phase')=='Ready' and len(list((BASE/'remote/wood').glob('*.npy')))>=woods.get('tiles',1)
    rows.append(progress('OpenStreetMap India',int(roads_ok)+int(woods_ok)+int(bool(mobile.get('sites'))),3,
        f"{roads.get('ways',0):,} roads · {woods.get('polygons',0):,} woodland polygons · {len(mobile.get('sites',[])):,} mobile sites"))
    replay=read(BASE/'nationwide/current.json',{})
    return dict(at=s['at'],sources=rows,grid=s['grid'],window=round(s['at']-s['history'][0]['at']),
        growth=speed('discovered'),maps=operators,
        test=replay.get('groups',{}).get('all'),tested=replay.get('at'),
        paused=(BASE/'v4/pause-training').exists(),points=s['points'])

if __name__=='__main__':
    print(sample()['entry'])

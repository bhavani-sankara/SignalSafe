"""Incremental, local Field data and a separate route-level V3 residual model."""
import csv
import hashlib
import json
from functools import lru_cache
import math
import sqlite3
import statistics
import time
import zlib
from collections import defaultdict

import field_checks as fc
from coverage_index import accumulate, cells, database, flush, parquet


def initialize(root):
    db=database(root/"trips.sqlite")
    db.executescript("""
      CREATE TABLE IF NOT EXISTS trips(
        file TEXT PRIMARY KEY,modified INTEGER,size INTEGER,sid TEXT,raw INTEGER,
        total INTEGER,valid INTEGER,dups INTEGER,held INTEGER,status TEXT,
        south REAL,north REAL,west REAL,east REAL,mask BLOB);
      CREATE INDEX IF NOT EXISTS session_id ON trips(sid);
      CREATE TABLE IF NOT EXISTS signals(
        sid TEXT,day TEXT,op TEXT,h INTEGER,fixes INTEGER,outages INTEGER,
        PRIMARY KEY(sid,day,op,h)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS gaps(a INTEGER,b INTEGER,op TEXT,sid TEXT,day TEXT,ms INTEGER);
      CREATE INDEX IF NOT EXISTS gapkey ON gaps(a,b,op);
      CREATE TABLE IF NOT EXISTS served(a INTEGER,b INTEGER,op TEXT,
        PRIMARY KEY(a,b,op)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS routes(route TEXT PRIMARY KEY,version TEXT);
      CREATE TABLE IF NOT EXISTS bounds(route TEXT PRIMARY KEY,south REAL,north REAL,west REAL,east REAL);
      CREATE INDEX IF NOT EXISTS route_lat ON bounds(south,north);
      CREATE INDEX IF NOT EXISTS trip_lat ON trips(south,north);
      CREATE TABLE IF NOT EXISTS observations(
        route TEXT,layer TEXT,section INTEGER,km REAL,day TEXT,sid TEXT,held INTEGER,
        pred REAL,dbm REAL,PRIMARY KEY(route,layer,section,km,day,sid)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS models(
        route TEXT,layer TEXT,section INTEGER,bias REAL,train_n INTEGER,train_days INTEGER,
        held_n INTEGER,before REAL,after REAL,optimistic INTEGER,pessimistic INTEGER,
        updates INTEGER,trained REAL,PRIMARY KEY(route,layer,section)) WITHOUT ROWID;

    """)
    return db


def held_out(sid):
    # Stable for the lifetime of a session, including revisits and later route additions.
    return int.from_bytes(hashlib.sha256(sid.encode()).digest()[:4],"big")%5==0


def unique(db,rows):
    for row in rows:
        # A different file name, UUID or serialization must not give a fix another vote.
        key=json.dumps(row[1:],sort_keys=True,separators=(",",":")).encode()
        digest=hashlib.blake2b(key,digest_size=16).digest()
        if db.execute("INSERT OR IGNORE INTO seen VALUES(?)",(digest,)).rowcount:
            yield row


@lru_cache(maxsize=8)
def route_index(path):
    index=defaultdict(list)
    with path.open() as f:
        for r in csv.DictReader(f):
            y,x=float(r["lat"]),float(r["lng"])
            pred=float(r["estimated_dbm"]) if r["estimated_dbm"] else None
            index[(*fc.cell(y,x),r["family"])].append((y,x,r["tech"],float(r["km"]),pred))
    return index


def match(db,route,index,rows,dirty):
    buckets=defaultdict(list)
    for sid,_,day,y,x,op,state,_,values in rows:
        if state!="service" or not values:
            continue
        for tech,(_,km,pred) in fc.nearby(index,y,x,op).items():
            if tech in values and pred is not None and math.isfinite(pred):
                buckets[op+" "+tech,int(km//2),km,day,sid,pred].append(values[tech])
    for (layer,section,km,day,sid,pred),values in buckets.items():
        held=held_out(sid)
        db.execute("INSERT INTO observations VALUES(?,?,?,?,?,?,?,?,?)",
                   (route,layer,section,km,day,sid,held,pred,statistics.median(values)))
        dirty[route,layer,section] |= not held


def fit(db,key,train):
    # Equal weight per route point and date. Only refit changed training sections.
    old=db.execute("SELECT bias,train_n,train_days,updates,trained FROM models "
                   "WHERE route=? AND layer=? AND section=?",key).fetchone()
    bias,n,days,updates,trained=old or (0.,0,0,0,None)
    query="""SELECT km,day,pred,avg(dbm) FROM observations
             WHERE route=? AND layer=? AND section=? AND held=? GROUP BY km,day"""
    if train:
        residuals=[(day,obs-pred) for _,day,pred,obs in db.execute(query,(*key,0))]
        n=len(residuals)
        days=len({day for day,_ in residuals})
        if n>=3 and days>=2:
            # Ridge regression with a local intercept and a five-observation prior at zero.
            bias=max(-12.,min(12.,sum(v for _,v in residuals)/(n+5)))
            updates+=1
            trained=time.time()
    held=good=bad=0
    before=after=0.
    for _,_,pred,obs in db.execute(query,(*key,1)):
        held+=1
        before+=abs(pred-obs)
        after+=abs(pred+bias-obs)
        good+=int(pred>=-110>obs)
        bad+=int(pred< -110<=obs)
    db.execute("REPLACE INTO models VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
               (*key,bias,n,days,held,before,after,good,bad,updates,trained))


def collapse(db,rows):
    groups={}
    counts=defaultdict(lambda:[0,0])
    for sid,_,day,y,x,op,state,data,values in rows:
        if state not in ("out","emergency","service"):
            continue
        for h in cells(y,x):
            count=counts[sid,day,op,h]
            count[0]+=1
            count[1]+=int(state in ("out","emergency") and data!="validated")
        for tech,value in values.items():
            accumulate(groups,y,x,op,tech,value,day)
    flush(db,groups)
    db.executemany("INSERT INTO signals VALUES(?,?,?,?,?,?)",((*k,*v) for k,v in counts.items()))
    visits,service=fc.gap_evidence(rows)
    db.executemany("INSERT OR IGNORE INTO served VALUES(?,?,?)",service)
    db.executemany("INSERT INTO gaps VALUES(?,?,?,?,?,?)",
                   ((*key,s,d,ms) for key,trips in visits.items() for (s,d),ms in trips.items()))


def add(db,name,path,models,dirty):
    stat=path.stat()
    meta=(name,stat.st_mtime_ns,stat.st_size)
    try:
        raw=fc.read_trip(path)
        sid,rows,total=fc.parse(raw)
        count=sum(1 for r in csv.reader(raw.decode("utf-8-sig").splitlines()) if r)-1
    except (ValueError,csv.Error,OverflowError,EOFError,zlib.error,fc.gzip.BadGzipFile):
        db.execute("INSERT INTO trips(file,modified,size,status) VALUES(?,?,?,'invalid')",meta)
        return
    if db.execute("SELECT 1 FROM trips WHERE sid=?",(sid,)).fetchone():
        db.execute("INSERT INTO trips(file,modified,size,status,dups) VALUES(?,?,?,'replay',?)",(*meta,count))
        return
    fresh=list(unique(db,rows))
    if not fresh:
        db.execute("INSERT INTO trips(file,modified,size,status,dups) VALUES(?,?,?,'replay',?)",(*meta,count))
        return
    ids={r[1] for r in fresh}
    mask=zlib.compress(bytes(r[1] in ids for r in rows)) if len(rows)!=len(fresh) else None
    ys=[r[3] for r in fresh]
    xs=[r[4] for r in fresh]
    db.execute("INSERT INTO trips VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
               (*meta,sid,len(raw),total,len(fresh),count-total+len(rows)-len(fresh),
                held_out(sid),"ok",min(ys),max(ys),min(xs),max(xs),mask))
    collapse(db,fresh)
    for (route,) in db.execute("""SELECT route FROM bounds
            WHERE north>=? AND south<=? AND east>=? AND west<=?""",
            (min(ys),max(ys),min(xs),max(xs))):
        match(db,route,route_index(models[route]),fresh,dirty)


def refresh_route(db,root,route,path,dirty):
    index=route_index(path)
    if not index:
        db.execute("INSERT INTO bounds VALUES(?,NULL,NULL,NULL,NULL)",(route,))
        return
    ys,xs,_=zip(*index)
    limits=((min(ys)-1)/444,(max(ys)+2)/444,(min(xs)-1)/424,(max(xs)+2)/424)
    db.execute("INSERT INTO bounds VALUES(?,?,?,?,?)",(route,*limits))
    for name,mask in db.execute("""SELECT file,mask FROM trips WHERE status='ok'
             AND north>=? AND south<=? AND east>=? AND west<=?""",limits):
        rows=fc.parse(fc.read_trip(root/name))[1]
        if mask:
            rows=[r for r,keep in zip(rows,zlib.decompress(mask),strict=True) if keep]
        match(db,route,index,rows,dirty)


def zones(db,weak,root):
    candidates=set()
    if weak.exists():
        with weak.open(encoding="utf-8-sig") as f:
            for r in csv.DictReader(f):
                candidates.add((int(r["a"]),int(r["b"]),r["family"]))
    report=root/"service_gaps.csv"
    events=repeat=confirmed=0
    with report.with_suffix(".tmp").open("w",newline="") as f:
        out=csv.writer(f)
        out.writerow("center_lat center_lng operator evidence days first_ist last_ist trai_candidate".split())
        for a,b,op,days,start,end,served,recurring in db.execute("""
            SELECT a,b,op,count(distinct day),min(day),max(day),
              EXISTS(SELECT 1 FROM served s WHERE (s.a,s.b,s.op)=(g.a,g.b,g.op)),
              max(EXISTS(SELECT 1 FROM gaps v WHERE (v.a,v.b,v.op)=(g.a,g.b,g.op)
                  AND v.sid<>g.sid AND v.day<>g.day AND v.ms>=g.ms+21600000))
            FROM gaps g GROUP BY a,b,op"""):
            status="mixed" if served else "repeat" if recurring else "single"
            candidate=int((a,b,op) in candidates)
            events+=1
            repeat+=int(status=="repeat")
            confirmed+=int(status=="repeat")*candidate
            out.writerow([round((a+.5)/444,6),round((b+.5)/424,6),op,status,days,start,end,candidate])
    report.with_suffix(".tmp").replace(report)
    return dict(events=events,repeats=repeat,corroborated=confirmed)


def reports(db,root):
    sessions,total,valid,dups,held,rejected,raw,stored,train=db.execute("""
        SELECT count(sid),sum(total),sum(valid),sum(dups),sum(held),sum(status='invalid'),
        sum(raw),sum(CASE WHEN status='ok' THEN size ELSE 0 END),sum(held=0) FROM trips""").fetchone()
    result=dict(sessions=sessions,total=total or 0,usable=valid or 0,duplicates=dups or 0,
                held=held or 0,rejected=rejected or 0,raw_bytes=raw or 0,stored_bytes=stored or 0,
                train=train or 0,field_cells=db.execute("SELECT count(distinct h) FROM signals WHERE h BETWEEN ? AND ?",
                  (0x8a0000000000000,0x8afffffffffffff)).fetchone()[0])
    routes={k:dict(run=v,layers={},trained=0,updates=0) for k,v in db.execute("SELECT * FROM routes")}
    for route,layer,active,updates,trained,n,before,after,fp,fn,samples in db.execute("""
         SELECT route,layer,sum(updates>0),sum(updates),max(trained),sum(held_n),
           sum(before),sum(after),sum(optimistic),sum(pessimistic),sum(train_n)
           FROM models GROUP BY route,layer"""):
        item=routes[route]
        item["trained"]+=active
        item["updates"]+=updates
        item["layers"][layer]=dict(n=n,train=samples,sections=active,last=trained,
            mae=round(before/n,2) if n else None,candidate=round(after/n,2) if n else None,
            optimistic=fp,pessimistic=fn)
    result["routes"]=routes
    result["updates"]=sum(v["updates"] for v in routes.values())
    result["trained"]=sum(v["trained"] for v in routes.values())
    return result


def export_models(db,root):
    path=root/"field_models.csv"
    with path.with_suffix(".tmp").open("w",newline="") as f:
        out=csv.writer(f)
        out.writerow("route base_run network start_km end_km bias_db train_points train_days held_points v3_mae candidate_mae updates trained_epoch".split())
        for r,v,layer,section,bias,n,days,h,b,a,u,t in db.execute("""
            SELECT route,version,layer,section,bias,train_n,train_days,held_n,before,after,updates,trained
            FROM models JOIN routes USING(route) ORDER BY route,layer,section"""):
            out.writerow((r,v,layer,2*section,2*section+2,bias,n,days,h,b/h if h else "",a/h if h else "",u,t))
    path.with_suffix(".tmp").replace(path)


def update(db,root,files,models,weak):
    old={n:(s,t) for n,s,t in db.execute("SELECT file,size,modified FROM trips")}
    files={p.relative_to(root).as_posix():p for p in files}
    rebuild=any(n not in files or (files[n].stat().st_size,files[n].stat().st_mtime_ns)!=v
                for n,v in old.items())
    dirty=defaultdict(bool)
    with db:
        db.execute("BEGIN IMMEDIATE")
        if rebuild:
            # Withdrawal is uncommon. Replay remaining field sessions to restore duplicate ownership.
            for table in ("trips","models","routes","bounds","observations","seen","served","gaps","signals","h3_stats"):
                db.execute("DELETE FROM "+table)
            old={}
        versions=dict(db.execute("SELECT * FROM routes"))
        indexed={r for r, in db.execute("SELECT route FROM bounds")}
        for key in versions.keys()|models.keys():
            version=models[key].parent.name if key in models else None
            if version==versions.get(key) and key in indexed:
                continue
            for table in ("routes","bounds","observations","models"):
                db.execute("DELETE FROM "+table+" WHERE route=?",(key,))
            if version:
                db.execute("INSERT INTO routes VALUES(?,?)",(key,version))
                refresh_route(db,root,key,models[key],dirty)
        new=sorted(files.keys()-old.keys())
        for name in new:
            add(db,name,files[name],models,dirty)
        for key,train in dirty.items():
            fit(db,key,train)
    result=reports(db,root)
    result.update(zones(db,weak,root))
    export_models(db,root)
    parquet(db,root/"field_h3.parquet","SELECT * FROM coverage")
    return dict(result,at=time.time(),phase="Watching",processed=len(new),changed=len(dirty))


def replays(root):
    path=root/"receipts.sqlite"
    if not path.exists():
        return 0
    with fc.closing(sqlite3.connect(path)) as db:
        row=db.execute("SELECT replays FROM counts WHERE id=1").fetchone()
        return row[0] if row else 0

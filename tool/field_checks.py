"""Parse field sessions and supervise incremental indexing and V3 calibration."""
import csv
from contextlib import closing
import gzip
import sqlite3
import datetime as dt
import io
import json
import math
import os
import re
import statistics
import threading
import time
import uuid
from collections import defaultdict
from pathlib import Path

from study import BASE, catalog, folder
from regional import radio_codes

ROOT = Path(os.environ.get("LOCALAPPDATA", Path.home()))/"SignalSafe"/"Field"
HEADER = "session,ms,lat,lng,accuracy,sim,network,state,data,lte,nr,age,mock".split(",")
LIMIT = 4 * 1024**2
IST = dt.timezone(dt.timedelta(hours=5.5))
CODES = radio_codes()
state = {"phase":"Starting"}
wake = threading.Event()
lock = threading.Lock()


def family(code):
    if not re.fullmatch(r"[0-9]{5,6}", code):
        return None
    return CODES.get(int(code[:3])*1000 + int(code[3:]))


def parse(raw):
    if len(raw)>LIMIT:
        raise ValueError()
    rows = csv.reader(io.StringIO(raw.decode("utf-8-sig")), strict=True)
    if next(rows,None)!=HEADER:
        raise ValueError()
    seen = {}
    session = None
    for row in rows:
        sid,ms,y,x,acc,sim,network,service,data,lte,nr,age,mock = row
        if str(uuid.UUID(sid))!=sid or (session and session!=sid):
            raise ValueError()
        session = sid
        ms,y,x,acc,age = int(ms),float(y),float(x),float(acc),int(age)
        if not (1577836800000<=ms<=time.time()*1000+60000 and 5<=y<=38 and 67<=x<=98
                and 0<acc<=100000 and mock in ("0","1")
                and service in ("service","out","emergency","disabled","unknown")
                and data in ("validated","unvalidated","unknown")
                and re.fullmatch("[0-9]{5,6}",sim) and re.fullmatch("[0-9]{0,6}",network)):
            raise ValueError()
        readings = {}
        for tech,value in (("4G",lte),("5G",nr)):
            if value:
                if service!="service" or not 0<=age<=10000 or not -150<=int(value)<=-30:
                    raise ValueError()
                readings[tech] = int(value)
        if ms in seen and seen[ms][0]!=row:
            raise ValueError()
        op = family(sim)
        usable = (acc<=35 and mock=="0" and op and (not network or family(network)==op)
                  and (service!="service" or network))
        day = dt.datetime.fromtimestamp(ms/1000,IST).date().isoformat()
        seen[ms] = (row,(sid,ms,day,y,x,op,service,data,readings) if usable else None)
    if not session or not any(v for _,v in seen.values()):
        raise ValueError()
    return session,[v for _,v in seen.values() if v],len(seen)


def accept(raw,root=None):
    compress=root is None or root.parent.name=='community'
    if root is None:
        root=ROOT
    sid,fixes,total = parse(raw)
    inbox = root/"inbox"
    inbox.mkdir(parents=True,exist_ok=True)
    target = inbox/(sid+".csv")
    with lock:
        if not target.exists() and (compress or target.with_suffix(".csv.gz").exists()):
            target=target.with_suffix(".csv.gz")
        duplicate = target.exists()
        if duplicate:
            if read_trip(target)!=raw:
                raise ValueError()
            with closing(sqlite3.connect(root/"receipts.sqlite",timeout=20)) as db, db:
                db.execute("CREATE TABLE IF NOT EXISTS counts(id INTEGER PRIMARY KEY,replays INTEGER)")
                db.execute("INSERT INTO counts VALUES(1,1) ON CONFLICT DO UPDATE SET replays=replays+1")
        else:
            temp = target.with_suffix(".part")
            with temp.open("wb") as f:
                f.write(gzip.compress(raw,compresslevel=5,mtime=0) if target.suffix==".gz" else raw)
                f.flush()
                os.fsync(f.fileno())
            temp.replace(target)
    wake.set()
    return dict(duplicate=duplicate,usable=len(fixes),total=total)


def read_trip(path):
    if path.stat().st_size>LIMIT+8192:
        raise ValueError()
    if path.suffix==".gz":
        with gzip.open(path,"rb") as f:
            return f.read(LIMIT+1)
    return path.read_bytes()


def cell(y,x):
    return math.floor(y*444),math.floor(x*424)


def nearby(index,y,x,op):
    a,b = cell(y,x)
    best = {}
    for i in range(a-1,a+2):
        for j in range(b-1,b+2):
            for lat,lng,tech,km,pred in index.get((i,j,op),()):
                d = 111195*math.hypot(y-lat,(x-lng)*math.cos(math.radians(y)))
                if d<=150 and (tech not in best or d<best[tech][0]):
                    best[tech]=(d,km,pred)
    return best


def evaluate(fixes,path):
    index = defaultdict(list)
    with path.open() as f:
        for r in csv.DictReader(f):
            y,x=float(r["lat"]),float(r["lng"])
            pred=float(r["estimated_dbm"]) if r["estimated_dbm"] else None
            index[(*cell(y,x),r["family"])].append((y,x,r["tech"],r["km"],pred))
    buckets = defaultdict(list)
    for _,_,day,y,x,op,s,_,readings in fixes:
        if s!="service" or not readings:
            continue
        for tech,(_,km,pred) in nearby(index,y,x,op).items():
            if tech in readings and pred is not None and math.isfinite(pred):
                buckets[op+" "+tech,km,day,pred].append(readings[tech])
    scores=defaultdict(list)
    for (layer,km,day,pred),values in buckets.items():
        scores[layer].append((pred,statistics.median(values)))
    return dict(run=path.parent.name,layers={k:dict(n=len(v),
        mae=round(statistics.mean(abs(p-m) for p,m in v),2),
        optimistic=sum(p>=-110>m for p,m in v),
        pessimistic=sum(m>=-110>p for p,m in v)) for k,v in scores.items()})


def gap_evidence(fixes):
    runs=defaultdict(list)
    visits=defaultdict(dict)
    service=set()
    for sid,ms,day,y,x,op,s,data,_ in sorted(fixes):
        key=(*cell(y,x),op)
        if s=="service" or data=="validated":
            service.add(key)
        chain=runs[sid,day,op]
        if s not in ("out","emergency") or data=="validated":
            chain.clear()
            continue
        if chain and (chain[-1][0]!=key or ms-chain[-1][1]>15000):
            chain.clear()
        chain.append((key,ms))
        if len(chain)>=3 and ms-chain[0][1]>=10000:
            visits[key].setdefault((sid,day),ms)
    return visits,service


def gaps(fixes,weak):
    candidates=set()
    if weak.exists():
        with weak.open(encoding="utf-8-sig") as f:
            for r in csv.DictReader(f):
                candidates.add((int(r["a"]),int(r["b"]),r["family"]))
    visits,service=gap_evidence(fixes)
    days={key:{d for _,d in group} for key,group in visits.items()}
    result=[]
    for key,dates in sorted(days.items()):
        a,b,op=key
        trips=visits[key]
        repeat=any(s!=t and d!=e and end-start>=21600000
                   for (s,d),start in trips.items() for (t,e),end in trips.items())
        status="mixed" if key in service else "repeat" if repeat else "single"
        result.append([round((a+.5)/444,6),round((b+.5)/424,6),op,status,len(dates),
                       min(dates),max(dates),int(key in candidates)])
    return result


def scan(root,files,models,weak):
    fixes=[]
    seen=set()
    rejected=total=0
    for path in files:
        try:
            if path.stat().st_size>LIMIT:
                raise ValueError()
            sid,rows,n=parse(path.read_bytes())
            if sid not in seen:
                seen.add(sid)
                fixes.extend(rows)
                total+=n
        except (ValueError,csv.Error,OverflowError):
            rejected+=1
    zones=gaps(fixes,weak)
    report=root/"service_gaps.csv"
    with report.with_suffix(".tmp").open("w",newline="") as f:
        out=csv.writer(f)
        out.writerow("center_lat center_lng operator evidence days first_ist last_ist trai_candidate".split())
        out.writerows(zones)
    report.with_suffix(".tmp").replace(report)
    return dict(phase="Watching",at=time.time(),sessions=len(seen),rejected=rejected,
                usable=len(fixes),total=total,events=len(zones),
                repeats=sum(r[3]=="repeat" for r in zones),
                corroborated=sum(r[3]=="repeat" and r[-1] for r in zones),
                routes={k:evaluate(fixes,p) for k,p in models.items()} if fixes else {})


def trip_files(root):
    for inbox in [root/"inbox",*(root/"community").glob("*/inbox")]:
        if inbox.is_symlink() or inbox.parent.is_symlink():
            continue
        for pattern in ("*.csv","*.csv.gz"):
            yield from (p for p in inbox.glob(pattern) if p.is_file() and not p.is_symlink())


def watch():
    global state
    db=previous=None
    while True:
        wake.clear()
        try:
            import field_scale
            (ROOT/"inbox").mkdir(parents=True,exist_ok=True)
            if db is None:
                db=field_scale.initialize(ROOT)
            files=sorted(trip_files(ROOT))
            models={}
            for key in catalog()[0]:
                dest=folder(key)/"v3"
                if (dest/"current.json").exists():
                    run=json.loads((dest/"current.json").read_bytes()).get("folder")
                    if run and (dest/run/"predictions.csv").exists():
                        models[key]=dest/run/"predictions.csv"
            weak=BASE/"operator_india/weak_signal.csv"
            signature=[(p,p.stat().st_mtime_ns,p.stat().st_size) for p in
                       [*files,*models.values(),weak] if p.exists()]
            changed=signature!=previous
            if changed:
                state=dict(state,phase="Checking trips")
                state=field_scale.update(db,ROOT,files,models,weak)
                previous=signature
            state=dict(state,replays=field_scale.replays(ROOT))
            # Route studies are offline diagnostics and cannot publish predictions.
        except Exception:
            import traceback
            traceback.print_exc()
            state={"phase":"Could not read field data - retrying"}
            previous=None
        wake.wait(30)

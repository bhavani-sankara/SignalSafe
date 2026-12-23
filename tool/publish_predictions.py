"""Publish only V3 road predictions improved on independent handset sessions."""
import csv
import hashlib
import json
import math
import secrets
import time
import requests
import forecast_release

import field_checks as checks
from field_sync import URL as RELAY, protect

URL=RELAY.rsplit("/",1)[0]+"/route-predictions"
KEY=checks.ROOT/"prediction-write.dpapi"
MIN_POINTS=5
status={"phase":"Checking validation"}
last_check=0
last_revision=0


def provision():
    KEY.parent.mkdir(parents=True,exist_ok=True)
    if not KEY.exists():
        with KEY.open("xb") as f:
            f.write(protect(secrets.token_hex(32).encode(),True))
    digest=hashlib.sha256(protect(KEY.read_bytes(),False)).hexdigest()
    (KEY.parent/"prediction-hash.env").write_text("PREDICTION_WRITE_HASH="+digest+"\n")


def post(payload,init=False):
    r=requests.post(URL+("?op=init" if init else ""),json=payload,
        headers={"X-Prediction-Key":protect(KEY.read_bytes(),False).decode()},
        timeout=(5,20),allow_redirects=False)
    if r.status_code!=200:
        raise ValueError("Write rejected")
    return r.json()


def version(points):
    return hashlib.sha256(json.dumps(points,separators=(",",":")).encode()).hexdigest()


def read_live():
    r=requests.get(URL,timeout=(5,20),allow_redirects=False)
    if r.status_code!=200:
        raise ValueError("Cannot verify prediction feed")
    data=r.json()
    if data["schema"]!=1 or data["version"]!=version(data["points"]):
        raise ValueError("Invalid release")
    return data


def gate(db,key,bias,updates):
    if not updates:
        return "collecting",0,None,None
    held=db.execute("""SELECT count(distinct sid),count(distinct day) FROM observations
        WHERE route=? AND layer=? AND section=? AND held=1""",key).fetchone()
    pairs=list(db.execute("""SELECT pred,avg(dbm) FROM observations
        WHERE route=? AND layer=? AND section=? AND held=1 GROUP BY km,day""",key))
    n=len(pairs)
    if n<MIN_POINTS or min(held)<2:
        return "waiting",n,None,None
    before=sum(abs(p-y) for p,y in pairs)/n
    after=sum(abs(round(p+bias,1)-y) for p,y in pairs)/n
    if after+1e-8>=before:
        reason="no_gain"
    elif sum(round(p+bias,1)>=-110>y for p,y in pairs)>sum(p>=-110>y for p,y in pairs):
        reason="weak_risk"
    else:
        reason="approved"
    return reason,n,before,after


def build(db,models):
    accepted={}
    report={k:dict(collecting=0,waiting=0,no_gain=0,weak_risk=0,approved=0,checks=[])
            for k in models}
    versions=dict(db.execute("SELECT route,version FROM routes"))
    if versions!={k:p.parent.name for k,p in models.items()}:
        raise ValueError("V3 changed during validation")
    for route,layer,section,bias,updates in db.execute(
            "SELECT route,layer,section,bias,updates FROM models ORDER BY route,layer,section"):
        key=route,layer,section
        reason,n,before,after=gate(db,key,bias,updates)
        entry=report[route]
        entry[reason]+=1
        if before is not None:
            entry["checks"].append(dict(layer=layer,start=section*2,held=n,
                before=round(before,3),after=round(after,3),reason=reason))
        if reason=="approved":
            accepted[key]=bias
    points={}
    for route in sorted({k[0] for k in accepted}):
        with models[route].open() as stream:
            for row in csv.DictReader(stream):
                op,tech=row["family"],row["tech"]
                key=route,op+" "+tech,int(float(row["km"])//2)
                if key not in accepted or not row["estimated_dbm"]:
                    continue
                pred=float(row["estimated_dbm"])+accepted[key]
                if not math.isfinite(pred) or not -150<=pred<=-30:
                    continue
                # Coordinates are drawn exclusively from the V3 road grid.
                address=round(float(row["lat"])*1e5),round(float(row["lng"])*1e5),op,tech
                val=round(round(pred,1)*10)
                points[address]=min(val,points.get(address,val))
    return [[*key,value] for key,value in sorted(points.items())],report


def publish(db,models,force=False):
    global status,last_check,last_revision
    revision=forecast_release.revision()
    if not force and revision==last_revision and time.monotonic()-last_check<300 and last_check:
        return
    last_check=time.monotonic()
    try:
        points,report=build(db,models)
        points,v4=forecast_release.merge(db,models,points)
        desired=version(points)
        status=dict(phase="Verifying feed",routes=report,eligible=len(points),checked=time.time(),v4=v4)
        live=read_live()
        if live["version"]!=desired or time.time()-live["made"]>86400:
            post(dict(version=desired,points=points))
            live=read_live()
        if live["version"]!=desired:
            raise ValueError("Release verification failed")
        last_revision=revision
        status=dict(status,phase="Live" if points else "Waiting for qualifying sections",
                    live=len(points),version=desired[:12],made=live["made"])
    except Exception as e:
        last_check=0
        status=dict(status,phase="Unverified · retrying",error=type(e).__name__,live=None)


if __name__=="__main__":
    import sys
    if sys.argv[1:]==["provision"]:
        provision()
    elif sys.argv[1:]==["init"]:
        post({},True)
        # Never overwrite an existing release on a transient read failure.
        print("Verified feed points",len(read_live()["points"]))

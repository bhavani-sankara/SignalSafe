"""Aggregate only observed grid cells intersected by the selected road."""
from collections import defaultdict
from datetime import date,timedelta
from functools import lru_cache
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import time
import zipfile
import history_sync

ROOT=Path(__file__).resolve().parents[1]
ASSET=ROOT/"assets/history/india.bin"
APK=ROOT/"build/field/SignalSafe.apk"
OPERATORS=("Airtel","BSNL","Jio","Vi")
status="Waiting"


def segments(line):
    """Yield every part split at a grid boundary, including sparse road edges."""
    for (x,y),(xx,yy) in zip(line,line[1:]):
        a=math.sin(math.radians(yy-y)/2)**2+math.cos(math.radians(y))*math.cos(math.radians(yy))*math.sin(math.radians(xx-x)/2)**2
        length=12742*math.asin(min(1,math.sqrt(a)))
        if not length:
            continue
        cuts={0.,1.}
        for start,end in ((x*424,xx*424),(y*444,yy*444)):
            for i in range(math.floor(min(start,end))+1,math.ceil(max(start,end))):
                cuts.add((i-start)/(end-start))
        cuts=sorted(cuts)
        for lo,hi in zip(cuts,cuts[1:]):
            t=(lo+hi)/2
            key=math.floor((y+t*(yy-y))*444)*16000+math.floor((x+t*(xx-x))*424)-28000
            yield key,length*(hi-lo)


def read_cells(raw):
    if raw[:4]!=b"IDT1":
        raise ValueError("Invalid history")
    layers=defaultdict(dict)
    for key,dbm,samples,first,last,days in struct.iter_unpack("<IhIHHH",raw[4:]):
        name=OPERATORS[(key%8)//2]+" "+("4G","5G")[key%2]
        layers[name][key//8]=(dbm,samples,first,last)
    return layers


def summarize(line,total,layers):
    distances=defaultdict(float)
    for cell,length in segments(line):
        distances[cell]+=length
    length=sum(distances.values())
    if not length:
        return {}
    total=total or length
    scale=total/length
    used=set()
    rows={}
    epoch=date(1970,1,1)
    for op,layer in sorted(layers.items()):
        matches=distances.keys() & layer.keys()
        used.update(matches)
        measured=scale*sum(distances[k] for k in matches)
        weak=scale*sum(distances[k] for k in matches if layer[k][0]<-1100)
        rows[op]=dict(cells=len(matches),samples=sum(layer[k][1] for k in matches),
            measured=round(measured,3),weak=round(weak,3),unknown=round(max(0,total-measured),3),
            first=(epoch+timedelta(days=min(layer[k][2] for k in matches))).isoformat() if matches else None,
            last=(epoch+timedelta(days=max(layer[k][3] for k in matches))).isoformat() if matches else None)
    measured=scale*sum(distances[k] for k in used)
    return dict(total=round(total,3),measured=round(measured,3),unknown=round(max(0,total-measured),3),rows=rows)


@lru_cache(maxsize=1)
def layers(revision):
    return read_cells(ASSET.read_bytes())


@lru_cache(maxsize=24)
def report(path,road_revision,revision):
    route=json.loads(path.read_bytes())["routes"][0]
    return summarize(route["geometry"]["coordinates"],route.get("distance",0)/1000,layers(revision))


@lru_cache(maxsize=2)
def same_build(asset_revision,apk_revision):
    try:
        with zipfile.ZipFile(APK) as z:
            return z.read("assets/flutter_assets/assets/history/india.bin")==ASSET.read_bytes()
    except (KeyError,OSError,zipfile.BadZipFile):
        return False


def snapshot(path):
    result=dict(phase=status, publication=history_sync.status)
    try:
        revision=ASSET.stat().st_mtime_ns
        result["updated"]=revision/1e9
        if path and path.is_file():
            result.update(report(path,path.stat().st_mtime_ns,revision))
        result["matching"]=same_build(revision,APK.stat().st_mtime_ns)
    except (KeyError,IndexError,OSError,ValueError,TypeError,struct.error):
        result["phase"]="History unavailable"
    return result


def watch():
    global status
    previous=None
    source=ROOT/"data/india/operator_india/observations"
    while True:
        try:
            signature=tuple(sorted((p.name,p.stat().st_size,p.stat().st_mtime_ns)
                                   for p in source.glob("*.parquet")))
            if signature and (previous!=signature or not ASSET.is_file()):
                status="Refreshing drive tests"
                subprocess.run([sys.executable,"tool/export_history.py","--if-changed"],
                    cwd=ROOT,check=True,timeout=900,stdout=subprocess.DEVNULL,
                    creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
                previous=signature
            status="Watching" if signature else "Waiting for drive tests"
            history_sync.cloud_status()
        except (OSError,subprocess.SubprocessError):
            status="Refresh failed · retrying"
        time.sleep(600)

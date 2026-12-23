"""Build an offline snapshot from measured TRAI drive tests only."""
import hashlib
import json
from pathlib import Path
import struct
import sys

ROOT=Path(__file__).resolve().parents[1]
sys.path.append(str(ROOT/"build/trai/deps"))
import pyarrow.parquet as pq
import pandas as pd

SOURCE=ROOT/"data/india/operator_india/observations"
ASSET=ROOT/"assets/history/india.bin"
LAYERS=["airtel","bsnl","jio","vi"]


def fingerprint(files):
    return hashlib.sha256(json.dumps([(p.name,p.stat().st_size,p.stat().st_mtime_ns)
                                      for p in files]).encode()).hexdigest()


def export(files=None):
    if files is None:
        files=sorted(SOURCE.glob("*.parquet"))
    signature=fingerprint(files)
    if not files:
        raise RuntimeError("No IDT observations available")
    df=pq.read_table(files,columns=["a","b","family","tech","stamp","dbm"]).to_pandas()
    df=df[df.family.isin(LAYERS)&df.tech.isin(["4G","5G"])&df.dbm.between(-150,-30)&df.stamp.notna()]
    df=df[(df.a>=2220)&(df.a<16872)&(df.b>=28408)&(df.b<41552)].copy()
    layer=df.family.map(dict(zip(LAYERS,range(4))))*2+(df.tech=="5G").astype(int)
    df["key"]=(df.a.astype("int64")*16000+df.b-28000)*8+layer
    # Equal weight per day, irrespective of the number of drive passes.
    values=df.groupby(["key","stamp"]).dbm.median().reset_index()
    values["day"]=(values.stamp.dt.normalize()-pd.Timestamp("1970-01-01")).dt.days
    daily=values.groupby(["key","day"]).dbm.agg(["median","size"]).reset_index()
    result=daily.groupby("key",sort=True).agg(dbm=("median","median"),n=("size","sum"),
        first=("day","min"),last=("day","max"),days=("day","size"))
    if result.empty:
        raise RuntimeError("No valid readings")
    ASSET.parent.mkdir(exist_ok=True)
    tmp=ASSET.with_suffix(".tmp")
    with tmp.open("wb") as out:
        out.write(b"IDT1")
        for key,dbm,n,first,last,days in result.itertuples():
            out.write(struct.pack("<IhIHHH",key,round(dbm*10),n,first,last,days))
    if fingerprint(files)!=signature:
        raise RuntimeError("Source batches changed during export")
    tmp.replace(ASSET)
    ASSET.with_name("version.txt").write_text(str(ASSET.stat().st_mtime_ns // 1000000))
    state=SOURCE.parent/"historical_snapshot.json"
    state.with_suffix(".tmp").write_text(json.dumps(dict(signature=signature,
        files=len(files),bytes=ASSET.stat().st_size,sha256=hashlib.sha256(ASSET.read_bytes()).hexdigest())))
    state.with_suffix(".tmp").replace(state)
    print(len(result),"cell layers",len(values),"distinct timestamp samples",values.stamp.min(),values.stamp.max())


if __name__=="__main__":
    files=sorted(SOURCE.glob("*.parquet"))
    state=SOURCE.parent/"historical_snapshot.json"
    saved=json.loads(state.read_bytes()) if state.exists() else {}
    if ("--if-changed" not in sys.argv or saved.get("signature")!=fingerprint(files)
            or not ASSET.exists() or hashlib.sha256(ASSET.read_bytes()).hexdigest()!=saved.get("sha256")):
        export(files)
    regional = ASSET.with_name("regional.bin")
    if not regional.exists() or regional.stat().st_mtime_ns < ASSET.stat().st_mtime_ns:
        from train_regional_signal import train
        train()

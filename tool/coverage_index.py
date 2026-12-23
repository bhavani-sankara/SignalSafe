"""Local, incremental TRAI and handset H3 indexes. No raw files are deleted."""
import hashlib
import json
import math
import os
import sqlite3
import struct
import sys
import time
import traceback
from collections import defaultdict
from functools import lru_cache
from pathlib import Path

from field_checks import ROOT
from study import BASE,write

sys.path.append(str(BASE.parents[1]/"build/trai/deps"))
from h3.api import basic_int as h3
import pyarrow as pa
import pyarrow.parquet as pq

SOURCE=BASE/"operator_india/observations"
INDEX=ROOT/"national.sqlite"
LEVELS=(10,9,8,7)


@lru_cache(80000)
def cells(y,x):
    fine=h3.latlng_to_cell(y,x,10)
    return (fine,*(h3.cell_to_parent(fine,r) for r in LEVELS[1:]))


def database(path):
    path.parent.mkdir(parents=True,exist_ok=True)
    db=sqlite3.connect(path,timeout=30)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=FULL")
    db.execute("PRAGMA cache_size=-49152")
    db.executescript("""
        CREATE TABLE IF NOT EXISTS h3_stats(
          resolution INTEGER,cell INTEGER,operator TEXT,tech TEXT,
          readings INTEGER,sum_dbm REAL,weak INTEGER,last_day TEXT,
          PRIMARY KEY(resolution,cell,operator,tech)) WITHOUT ROWID;
        CREATE VIEW IF NOT EXISTS coverage AS SELECT resolution,printf('%x',cell) h3,
          operator,tech,readings,round(sum_dbm/readings,2) mean_dbm,weak,last_day FROM h3_stats;
        CREATE TABLE IF NOT EXISTS seen(digest BLOB PRIMARY KEY) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS batches(
          name TEXT PRIMARY KEY,size INTEGER,modified INTEGER,source_rows INTEGER,
          kept INTEGER,duplicates INTEGER,invalid INTEGER);
    """)
    return db


def accumulate(groups,y,x,op,tech,value,day):
    for level,cell in zip(LEVELS,cells(y,x)):
        key=(level,cell,op,tech)
        row=groups.setdefault(key,[0,0.,0,day])
        row[0]+=1
        row[1]+=value
        row[2]+=int(value < -110)
        row[3]=max(day,row[3])


def flush(db,groups):
    db.executemany("""INSERT INTO h3_stats VALUES(?,?,?,?,?,?,?,?)
        ON CONFLICT DO UPDATE SET readings=readings+excluded.readings,
        sum_dbm=sum_dbm+excluded.sum_dbm,weak=weak+excluded.weak,
        last_day=max(last_day,excluded.last_day)""",
        ((*key,*row) for key,row in groups.items()))


def ingest(db,path):
    meta=path.stat()
    with db:
        db.execute("BEGIN IMMEDIATE")
        if db.execute("SELECT 1 FROM batches WHERE name=?",(path.name,)).fetchone():
            return
        count=kept=invalid=0
        source=pq.ParquetFile(path)
        for batch in source.iter_batches(batch_size=16384,columns=["lat","lng","stamp","family","tech","dbm"]):
            groups={}
            for y,x,stamp,op,tech,value in zip(*(c.to_pylist() for c in batch.columns)):
                count+=1
                if (not op or tech not in ("4G","5G") or stamp is None or
                    y is None or x is None or not (5<=y<=38 and 67<=x<=98 and -150<=value<=-30)):
                    invalid+=1
                    continue
                raw=struct.pack(">ddd",y,x,value)+(op+"|"+tech+"|"+stamp.isoformat()).encode()
                digest=hashlib.blake2b(raw,digest_size=16).digest()
                if not db.execute("INSERT OR IGNORE INTO seen VALUES(?)",(digest,)).rowcount:
                    continue
                kept+=1
                accumulate(groups,y,x,op,tech,value,stamp.date().isoformat())
            flush(db,groups)
        db.execute("INSERT INTO batches VALUES(?,?,?,?,?,?,?)",
                   (path.name,meta.st_size,meta.st_mtime_ns,count,kept,count-kept-invalid,invalid))


def summary(db,total,phase):
    row=db.execute("""SELECT count(*),coalesce(sum(source_rows),0),coalesce(sum(kept),0),
        coalesce(sum(duplicates),0),coalesce(sum(invalid),0),coalesce(sum(size),0) FROM batches""").fetchone()
    return dict(phase=phase,at=time.time(),planned=total,done=row[0],raw=row[1],unique=row[2],
                duplicates=row[3],invalid=row[4],source_bytes=row[5],
                cells=dict(db.execute("SELECT resolution,count(distinct cell) FROM h3_stats GROUP BY resolution")))


def parquet(db,path,query):
    tmp=path.with_suffix(".tmp")
    cursor=db.execute(query)
    names=[d[0] for d in cursor.description]
    writer=None
    try:
        while batch:=cursor.fetchmany(32768):
            table=pa.Table.from_arrays([pa.array(col) for col in zip(*batch)],names)
            if writer is None:
                writer=pq.ParquetWriter(tmp,table.schema,compression="zstd")
            writer.write_table(table)
    finally:
        if writer:
            writer.close()
    if writer:
        tmp.replace(path)
    elif path.exists():
        path.unlink()  # Derived export only. No obsolete measurements after withdrawal.


def run():
    db=database(INDEX)
    status=ROOT/"national.json"
    while not (ROOT/"pause-index").exists():
        try:
            files={p.name:p for p in SOURCE.glob("*.parquet")}
            old={n:(s,m) for n,s,m in db.execute("SELECT name,size,modified FROM batches")}
            if any(n not in files or (files[n].stat().st_size,files[n].stat().st_mtime_ns)!=v
                   for n,v in old.items()):
                raise ValueError("Published TRAI cache changed. Rebuild the derived index.")
            todo=sorted(files.keys()-old.keys())
            for i,name in enumerate(todo):
                if (ROOT/"pause-index").exists():
                    return
                if i%10==0:
                    write(status,summary(db,len(files),"Indexing"))
                ingest(db,files[name])
            output=ROOT/"india_h3.parquet"
            if todo or not output.exists() or output.stat().st_mtime_ns<INDEX.stat().st_mtime_ns:
                parquet(db,output,"SELECT * FROM coverage")
            info=summary(db,len(files),"Watching")
            info.update(export_bytes=output.stat().st_size if output.exists() else 0)
            write(status,info)
        except Exception:
            traceback.print_exc()
            write(status,dict(phase="Index error · check regional.log",at=time.time()))
        time.sleep(90)


if __name__=="__main__":
    run()

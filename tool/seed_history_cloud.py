"""One-time migration of IDT timestamp medians and pending tile paths."""
import sqlite3
import struct
import time
import requests
import export_history as e
import history_sync as h

session = requests.Session()
session.headers['x-job'] = (h.checks.ROOT/'history-job.env').read_text().strip().split('=',1)[1]

def call(**body):
    for attempt in range(4):
        try:
            r = session.post(h.URL.replace('coverage-history','history-worker'),
                json=body, timeout=45, allow_redirects=False)
            if not r.ok:
                print(r.status_code, r.text[:120])
            r.raise_for_status()
            return r.json()
        except requests.RequestException:
            if attempt == 3:
                raise
            time.sleep(3*(attempt+1))

def seed():
    if call(op='status')['ready']:
        raise RuntimeError("Cloud history already initialized")
    root = e.ROOT/'data/trai/india'
    with sqlite3.connect((root/'queue.sqlite').as_uri()+'?mode=ro',uri=True) as db:
        jobs = {f'{l}/{z}/{x}/{y}' for l,z,x,y in db.execute(
            "select layer,z,x,y from jobs where state in ('todo','failed') or (z=15 and state='done')")}
    files = sorted(e.SOURCE.glob('*.parquet'))
    for f in files:
        jobs.difference_update(str(v).removesuffix('.pbf') for v in
            e.pq.read_table(root/'points'/f.name,columns=['source_tile']).column(0).unique().to_pylist())
    d=e.pq.read_table(files,columns=['family','stamp','tech','a','b','dbm']).to_pandas()
    d=d[d.family.isin(e.LAYERS)&d.tech.isin(['4G','5G'])&d.dbm.between(-150,-30)&
        d.a.between(2220,16871)&d.b.between(28408,41551)&d.stamp.notna()].copy()
    d['key']=(d.a.astype('int64')*16000+d.b-28000)*8+d.family.map(
        dict(zip(e.LAYERS,range(4))))*2+(d.tech=='5G').astype(int)
    v=d.groupby(['key','stamp']).dbm.median().reset_index()
    seconds=(v.stamp-e.pd.Timestamp('1970-01-01')).dt.total_seconds().astype('int64')
    v['packed']=seconds*10000000+(-v.dbm*10000).round().astype('int64')
    v['day']=seconds//86400
    daily=v.groupby(['key','day']).dbm.median().reset_index()
    summary=daily.groupby('key').agg(dbm=('dbm','median'),first=('day','min'),last=('day','max'),days=('day','size'))
    values=v.groupby('key').packed.agg(list)
    assert len(summary)>45000 and jobs
    print(len(summary),len(v),len(jobs),flush=True)
    call(op='seed',jobs=sorted(jobs),cells=[])
    batch=[]
    n=0
    for k,dbm,first,last,days in summary.itertuples():
        samples=values.at[k]
        rec=struct.pack('<IhIHHH',k,round(dbm*10),len(samples),first,last,days)
        batch.append([k,rec.hex(),samples])
        n+=len(samples)
        if n>95000:
            call(op='seed',jobs=[],cells=batch)
            batch=[]
            n=0
    if batch:
        call(op='seed',jobs=[],cells=batch)
    print(call(op='status'))
    call(op='enable',count=len(summary))

if __name__=='__main__':
    seed()

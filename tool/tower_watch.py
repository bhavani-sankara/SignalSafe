"""Refresh nationwide site evidence without confusing handset samples with towers."""
import hashlib,json,os,re,sys,time,traceback
from pathlib import Path
import numpy as np
import pandas as pd
import requests
from study import BASE,catalog,folder,write
from regional import radio_codes
from tower_osm import ROOT,osm,scan,DEM
from v4_data import read

URL='https://download.geofabrik.de/asia/india/updates'
COLUMNS=['family','radio','lat','lon','source','date']
def delta(base,sequence):
    key=f'{sequence:09d}'
    url=URL+'/'+key[:3]+'/'+key[3:6]+'/'+key[6:]+'.osc.gz'
    path=ROOT/'changes.osc.gz'
    with requests.get(url,stream=True,timeout=(10,90)) as r:
        r.raise_for_status()
        with path.open('wb') as f:
            for part in r.iter_content(1024*512): f.write(part)
    rows={r['id']:r for r in base}
    # Delta files contain node coordinates. Ways can reference unchanged nodes
    # so do not manufacture new centroids from partial way geometries.
    with osm.io.Reader(str(path),osm.osm.NODE|osm.osm.WAY) as reader:
        class Visitor(osm.SimpleHandler):
            def way(self,obj):
                if obj.deleted or obj.tags.get('communication:mobile_phone')=='no':
                    rows.pop('w'+str(obj.id),None)
            def node(self,obj):
                tag='n'+str(obj.id)
                rows.pop(tag,None)
                if obj.deleted or not obj.location.valid():return
                t=dict(obj.tags)
                if t.get('communication:mobile_phone')=='no' or any(k in t for k in ('abandoned','disused','demolished')):return
                nr=any(k.lower() in ('communication:mobile_phone:5g','communication:mobile_phone:nr') and v.lower()=='yes'
                    for k,v in t.items()) or bool(re.search(r'\b(5g|nr)\b',t.get('communication:mobile_phone',''),re.I))
                if not nr and t.get('communication:mobile_phone')!='yes':return
                label=' '.join(t.get(k,'') for k in ['operator','network','brand']).lower()
                ops=sorted(set('vi' if k in ('vodafone','idea') else k for k in re.findall(r'\b(jio|airtel|bsnl|vi|vodafone|idea)\b',label)))
                rows[tag]=dict(id=tag,edit=str(obj.timestamp.date()),lat=obj.location.lat,lon=obj.location.lon,mobile=True,nr=nr,operators=ops)
        osm.apply(reader,Visitor())
    path.unlink()
    return list(rows.values())

def refresh():
    base=read(ROOT/'osm.json')
    if not base:
        name=read(BASE/'cells/osm-mobile.json')['source']
        base=dict(source=name,rows=scan(DEM.parent/name))
        write(ROOT/'osm.json',base)
    state=read(ROOT/'updates.json')
    if not state or state['source']!=base['source']:
        with osm.io.Reader(str(DEM.parent/base['source'])) as r:
            seq=int(r.header().get('osmosis_replication_sequence_number'))
            date=r.header().get('osmosis_replication_timestamp')[:10]
        state=dict(source=base['source'],sequence=seq,date=date,rows=base['rows'])
        write(ROOT/'updates.json',state)
    r=requests.get(URL+'/state.txt',timeout=20)
    r.raise_for_status()
    target=int(re.search(r'sequenceNumber=(\d+)',r.text)[1])
    stamp=re.search(r'timestamp=(\d{4}-\d\d-\d\d)',r.text)[1]
    for seq in range(state['sequence']+1,target+1):
        rows=delta(state['rows'],seq)
        state.update(sequence=seq,rows=rows)
        if seq==target:state['date']=stamp
        write(ROOT/'updates.json',state)
        time.sleep(1)
    return state

def valid(frame):
    d=frame.copy()
    for k in ['lat','lon']:d[k]=pd.to_numeric(d[k],errors='coerce')
    d=d[d.lat.between(6,38)&d.lon.between(68,98)&d.family.isin(['airtel','bsnl','jio','vi'])
        &d.radio.isin(['LTE','NR'])].copy()
    return d[COLUMNS].sort_values('date').drop_duplicates(['family','radio','lat','lon'],keep='last')

def build(state):
    rows=[]
    for r in state['rows']:
        if not r['mobile']:continue
        for op in r['operators'] or ['unknown']:
            rows.append([op,'NR' if r['nr'] else 'mobile',r['lat'],r['lon'],'OSM',r['edit']])
    mobile=pd.DataFrame(rows,columns=COLUMNS).drop_duplicates()
    samples=[]
    m=read(BASE/'v3/cells.json')
    if m and m.get('rows'):
        d=pd.read_parquet(BASE/'v3'/m['file'])
        d['family']=(1000*d.mcc+d.net).map(radio_codes())
        d['date']=pd.to_datetime(d.updated,unit='s',errors='coerce',utc=True).dt.strftime('%Y-%m-%d') if 'updated' in d else ''
        d['source']='OpenCellID snapshot'
        samples.append(valid(d))
    for k in catalog()[0]:
        api=read(folder(k)/'v3/api_cells.json').get('sites',[])
        if api:
            samples.append(valid(pd.DataFrame(api).assign(source='OpenCellID API',date='')))
    for path in sorted((ROOT/'licensed').glob('*.csv')):
        d=pd.read_csv(path,dtype=str)
        if not set(COLUMNS+['license','accuracy_m'])<=set(d.columns):raise ValueError('Incomplete site metadata')
        dates=pd.to_datetime(d.date,errors='coerce',utc=True)
        good=dates.between(pd.Timestamp('2023-04-18',tz='UTC'),pd.Timestamp.now(tz='UTC')) & pd.to_numeric(
             d.accuracy_m,errors='coerce').between(0,250)&d.license.notna()&d.source.notna()
        samples.append(valid(d[good].assign(source='Licensed import')))
    combined=pd.concat([mobile,*samples],ignore_index=True).drop_duplicates().sort_values(COLUMNS)
    combined=combined[combined.lat.between(6,38)&combined.lon.between(68,98)].copy()
    digest=hashlib.sha256(combined.to_csv(index=False).encode()).hexdigest()[:20]
    path=ROOT/('sites-'+digest+'.parquet')
    if not path.exists():
        tmp=path.with_suffix('.part')
        combined.to_parquet(tmp,index=False,engine='pyarrow')
        tmp.replace(path)
    osm_sites=mobile.drop_duplicates(['lat','lon'])
    api=read(BASE/'v3/cell_check.json')
    report=dict(file=path.name,revision=digest,asOf=state['date'],seq=state['sequence'],
        osm=len(osm_sites),recent=int((osm_sites.date>'2023-04-17').sum()),
        nr=int((combined.radio=='NR').sum()),namedNr=int(((combined.radio=='NR')&(combined.family!='unknown')).sum()),
        nrSites=int(len(combined[combined.radio=='NR'].drop_duplicates(['lat','lon']))),
        snapshot=api.get('date'),snapshotRows=api.get('rows'),api=bool(os.getenv('OPENCELLID_TOKEN')),
        imported=int((combined.source=='Licensed import').sum()),checked=time.time())
    write(ROOT/'current.json',report)
    return report

def run():
    (ROOT/'licensed').mkdir(exist_ok=True)
    stamp=None
    due=0
    while not (ROOT/'stop').exists():
        try:
            if time.time()>=due:
                write(ROOT/'status.json',dict(phase='Checking map updates',at=time.time()))
                try:
                    refresh()
                    due=time.time()+86400
                except Exception:
                    traceback.print_exc()
                    due=time.time()+1800
            state=read(ROOT/'updates.json')
            files=[ROOT/'updates.json',BASE/'v3/cells.json',BASE/'v3/cell_check.json',*(ROOT/'licensed').glob('*.csv'),
                   *[folder(k)/'v3/api_cells.json' for k in catalog()[0]]]
            sig=[(str(p),p.stat().st_mtime_ns) for p in files if p.exists()]
            if state and sig!=stamp:
                print(build(state),flush=True)
                stamp=sig
            write(ROOT/'status.json',dict(phase='Watching' if state and due-time.time()>1800 else 'Checking again soon',at=time.time(),next=due))
        except Exception as e:
            traceback.print_exc()
            write(ROOT/'status.json',dict(phase='Retry pending',at=time.time(),error=type(e).__name__))
        time.sleep(120)

if __name__=='__main__':
    import msvcrt
    ROOT.mkdir(exist_ok=True)
    with (ROOT/'watch.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        run()

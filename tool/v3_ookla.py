"""Fetch latest Ookla mobile performance quarter for local research only."""
import re
import time
import xml.etree.ElementTree as ET
import requests
import pyarrow.parquet as pq

from study import BASE, write
ROOT = BASE/'v3'
BUCKET = 'https://ookla-open-data.s3.amazonaws.com/'


def update():
    ROOT.mkdir(exist_ok=True)
    r = requests.get(BUCKET,params={'list-type':2,'prefix':'parquet/performance/type=mobile/'},timeout=40)
    r.raise_for_status()
    key,size = max((c.findtext('{*}Key'),int(c.findtext('{*}Size')))
        for c in ET.fromstring(r.content).findall('{*}Contents')
        if c.findtext('{*}Key').endswith('_performance_mobile_tiles.parquet'))
    if not re.fullmatch(r'parquet/performance/type=mobile/year=\d{4}/quarter=[1-4]/[\d-]+_performance_mobile_tiles.parquet',key):
        raise ValueError('Unknown dataset format')
    path = ROOT/key.split('/')[-1]
    tmp = path.with_suffix('.part')
    if not path.exists():
        offset = tmp.stat().st_size if tmp.exists() else 0
        if offset < size:
            with requests.get(BUCKET+key,headers={'Range':f'bytes={offset}-'},stream=True,timeout=60) as data:
                data.raise_for_status()
                if data.status_code==206 and not data.headers['Content-Range'].startswith(f'bytes {offset}-'):
                    raise ValueError('Invalid byte range')
                with tmp.open('ab' if data.status_code==206 else 'wb') as f:
                    for block in data.iter_content(1024*1024):
                        f.write(block)
                        if f.tell() % (16*1024*1024)==0:
                            try:
                                write(ROOT/'transfer.json',dict(bytes=f.tell(),size=size))
                            except PermissionError:
                                pass
        if tmp.stat().st_size!=size:
            raise ValueError('Incomplete download')
        print(pq.ParquetFile(tmp).schema.names,flush=True)
        tmp.replace(path)
    write(ROOT/'ookla.json',dict(file=path.name,source=BUCKET+key,size=size,checked=time.time()))


if __name__=='__main__':
    update()

"""Verified OpenCelliD snapshots via yuiseki, CC BY-SA 4.0. Local India subset."""
import hashlib
import re
import time
import requests
import pyarrow.parquet as pq
from study import BASE, write

ROOT = BASE/'v3'


def update():
    ROOT.mkdir(exist_ok=True)
    meta = requests.get('https://huggingface.co/api/datasets/yuiseki/opencellid?blobs=true',timeout=30)
    meta.raise_for_status()
    info = meta.json()
    filename,size,sha = max((s['rfilename'],s['size'],s['lfs']['sha256']) for s in info['siblings']
        if re.fullmatch(r'parquet/\d{4}-\d{2}-\d{2}/cell_towers.parquet',s['rfilename']))
    url = 'https://huggingface.co/datasets/yuiseki/opencellid/resolve/'+info['sha']+'/'+filename
    path = ROOT/('cells-'+sha[:16]+'.parquet')
    if not path.exists():
        tmp = path.with_suffix('.part')
        offset = tmp.stat().st_size if tmp.exists() else 0
        if offset<size:
            with requests.get(url,headers={'Range':f'bytes={offset}-'},stream=True,timeout=90) as r:
                r.raise_for_status()
                with tmp.open('ab' if r.status_code==206 else 'wb') as out:
                    for block in r.iter_content(1024**2):
                        out.write(block)
        with tmp.open('rb') as src:
            if hashlib.file_digest(src,'sha256').hexdigest()!=sha:
                tmp.unlink()
                raise ValueError('Snapshot checksum mismatch')
        tmp.replace(path)
    print(pq.ParquetFile(path).schema.names)
    table = pq.read_table(path,filters=[('mcc','in',[404,405])])
    if not len(table):
        write(ROOT/'cell_check.json',dict(date=filename.split('/')[1],rows=0,source=url,
              sha256=sha,checked=time.time()))
        return
    india = path.with_suffix('.india.parquet')
    if not india.exists():
        pq.write_table(table,india.with_suffix('.tmp'))
        india.with_suffix('.tmp').replace(india)
    write(ROOT/'cells.json',dict(date=filename.split('/')[1],file=india.name,rows=len(table),
        source=url,sha256=sha,checked=time.time(),license='OpenCelliD via yuiseki, CC BY-SA 4.0, MCC 404/405 subset'))
    write(ROOT/'cell_check.json',dict(date=filename.split('/')[1],rows=len(table),checked=time.time()))


if __name__=='__main__':
    update()

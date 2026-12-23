"""Fetch validated Copernicus GLO-30 elevation tiles, resuming by tile."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import sys
import time

ROOT = Path(os.environ.get('LOCALAPPDATA', Path.home())) / 'SignalSafe/india/elevation'
BASE = 'https://copernicus-dem-30m.s3.amazonaws.com'


def tiles(text):
    result = {}
    for line in text.splitlines():
        m = re.fullmatch(r'Copernicus_DSM_COG_10_N(\d\d)_00_E(\d{3})_00_DEM', line.strip())
        if m:
            y, x = map(int, m.groups())
            if 6 <= y < 38 and 68 <= x < 98:
                result[y, x] = m[0]
    if not result:
        raise ValueError('Empty Copernicus catalogue')
    return sorted(result.items())


def download(session, key, name, path):
    import rasterio
    part = path.with_suffix('.partial')
    md5 = hashlib.md5()
    with session.get(f'{BASE}/{name}/{name}.tif', stream=True, timeout=(15,90)) as r:
        r.raise_for_status()
        with part.open('wb') as out:
            for chunk in r.iter_content(1024*1024):
                md5.update(chunk)
                out.write(chunk)
        if part.stat().st_size != int(r.headers['Content-Length']):
            raise ValueError('Short download')
        etag = r.headers.get('ETag', '').strip('"')
        if re.fullmatch('[a-fA-F0-9]{32}', etag) and etag.lower() != md5.hexdigest():
            raise ValueError('Checksum mismatch')
    y, x = key
    with rasterio.open(part) as ds:
        if (ds.crs.to_epsg() != 4326 or ds.height != 3600 or ds.count != 1
                or abs(ds.bounds.left-x) > .001 or abs(ds.bounds.bottom-y) > .001):
            raise ValueError('Unexpected raster metadata')
        ds.read(1, out_shape=(8,8))
    part.replace(path)


def main():
    import requests
    ROOT.mkdir(parents=True, exist_ok=True)
    catalog = ROOT / 'catalog-30.txt'
    if sys.argv[1:] == ['pause']:
        (ROOT / 'pause').touch()
        return
    session = requests.Session()
    if not catalog.exists():
        r = session.get(BASE+'/tileList.txt', timeout=60)
        r.raise_for_status()
        tiles(r.text)
        catalog.write_bytes(r.content)
    plan = tiles(catalog.read_text())
    paths = [(key, name, ROOT / (name+'.tif')) for key, name in plan]
    ready = [p for _,_,p in paths if p.exists()]
    print(ROOT, len(ready), '/', len(plan), 'verified tiles, bytes', sum(p.stat().st_size for p in ready))
    if sys.argv[1:] == ['status']:
        return
    if sys.argv[1:] != ['run']:
        raise SystemExit('Use run, pause or status')
    import msvcrt
    with (ROOT/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        (ROOT/'pause').unlink(missing_ok=True)
        failures = 0
        remaining = [entry for entry in paths if not entry[2].exists()]
        while remaining:
            key,name,path = remaining.pop(0)
            i = len(plan)-len(remaining)
            if path.exists():
                continue
            if (ROOT/'pause').exists() or shutil.disk_usage(ROOT).free < 10*1024**3:
                print('Paused by flag or low disk space')
                return
            for attempt in range(4):
                try:
                    download(session, key, name, path)
                    print(i, len(plan), name, path.stat().st_size, flush=True)
                    failures = 0
                    break
                except (requests.RequestException, OSError, ValueError) as exc:
                    print('ERROR', name, exc, flush=True)
                    response = getattr(exc, 'response', None)
                    if response is not None and response.status_code in (401,403,429):
                        raise
                    time.sleep(10 * 2**attempt)
            else:
                failures += 1
                if failures >= 3:
                    raise RuntimeError('Consecutive failed tiles. Rerun to resume.')
            time.sleep(.5)
        print('Missing tiles:', sum(not path.exists() for _,_,path in paths))


if __name__ == '__main__':
    main()

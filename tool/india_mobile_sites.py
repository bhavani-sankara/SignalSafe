"""Enrich the bundled India OSM index with explicit mobile tags from the same extract."""
import hashlib
import json
import os
from pathlib import Path
import re
import time

ROOT = Path(__file__).resolve().parents[1]
CACHE = Path(os.environ.get('LOCALAPPDATA', Path.home())) / 'SignalSafe/india'
DEST = ROOT / 'data/india/cells/osm-mobile.json'


def fetch(name):
    import requests
    if not re.fullmatch(r'india-\d{6}\.osm\.pbf', name):
        raise ValueError('Unknown extract name')
    url = 'https://download.geofabrik.de/asia/india/' + name
    CACHE.mkdir(parents=True, exist_ok=True)
    dest = CACHE/name
    tmp = dest.with_suffix('.partial')
    check = requests.get(url+'.md5', timeout=30)
    check.raise_for_status()
    expected = check.text.split()[0]
    if dest.exists():
        with dest.open('rb') as f:
            if hashlib.file_digest(f, 'md5').hexdigest() == expected:
                return dest
    offset = tmp.stat().st_size if tmp.exists() else 0
    headers = {'Range': f'bytes={offset}-'} if offset else {}
    with requests.get(url, headers=headers, stream=True, timeout=(15,120)) as r:
        r.raise_for_status()
        with tmp.open('ab' if r.status_code == 206 else 'wb') as f:
            for i, chunk in enumerate(r.iter_content(1024**2)):
                f.write(chunk)
                if i%50 == 0:
                    print('bytes',f.tell(),flush=True)
    with tmp.open('rb') as f:
        if hashlib.file_digest(f,'md5').hexdigest() != expected:
            raise ValueError('Geofabrik checksum mismatch')
    tmp.replace(dest)
    return dest


def main():
    import osmium
    index = json.loads((ROOT/'assets/map/india-towers.json').read_text(encoding='utf-8'))
    import requests
    for attempt in range(8):
        try:
            path = fetch(index['source'])
            break
        except requests.RequestException as exc:
            if exc.response is not None or attempt == 7:
                raise
            print('Network interrupted. Resuming from disk.', flush=True)
            time.sleep(min(300, 10 * 2**attempt))
    sites = {row[2]: row for row in index['sites']}
    output = []
    tags = osmium.filter.TagFilter(('communication:mobile_phone','yes'))
    for obj in osmium.FileProcessor(str(path), osmium.osm.NODE | osmium.osm.WAY).with_filter(tags):
        key = ('node/' if obj.is_node() else 'way/') + str(obj.id)
        if key not in sites:
            continue
        lat,lng,_,name,operator = sites[key]
        output.append(dict(osm_id=key,lat=lat,lng=lng,name=name,operator=operator,
                           height_raw=obj.tags.get('height'),man_made=obj.tags.get('man_made'),
                           mobile=obj.tags.get('communication:mobile_phone')))
    if not output:
        raise ValueError('No matching sites')
    index['sites'] = output
    DEST.parent.mkdir(parents=True, exist_ok=True)
    tmp = DEST.with_suffix('.partial')
    tmp.write_text(json.dumps(index,ensure_ascii=False),encoding='utf-8')
    tmp.replace(DEST)
    print(len(output), 'explicit mobile sites', DEST)


if __name__ == '__main__':
    main()

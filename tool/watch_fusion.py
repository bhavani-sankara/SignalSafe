"""One local scheduler for registered routes. Keep IDT and UDT writers independent."""
import os
import sqlite3
import subprocess
import sys
import time
import traceback

from live_dashboard import workers
from regional import REPO
from study import BASE, catalog, folder, write
from export_trai_idt import FAMILIES

ROOT = BASE/'udt'


def progress(studies, selected='india'):
    tiles = {tuple(t) for k,s in studies.items() if s.get('endpoints')
             and selected in ('india',k) for t in s['tiles']}
    total = len(tiles)*len(FAMILIES)
    dbfile = ROOT/'coverage.sqlite'
    checked = 0
    if dbfile.exists():
        with sqlite3.connect(dbfile.as_uri()+'?mode=ro',uri=True) as db:
            checked = sum((x,y) in tiles for op,x,y in db.execute('SELECT op,x,y FROM tiles')
                          if op in FAMILIES)
    return dict(checked=checked,total=total)


def watch():
    env = dict(os.environ,PYTHONPATH=str(REPO/'build/trai/deps'))
    collector = None
    retry = 0
    seen = {}
    while not (ROOT/'stop').exists():
        try:
            studies = catalog()[0]
            q = progress(studies)
            if collector and collector.poll() is not None:
                if collector.returncode:
                    retry = time.time()+900
                collector = None
            if (q['checked']<q['total'] and not collector and time.time()>retry
                    and 'trai_udt' not in workers() and not (ROOT/'pause').exists()):
                collector = subprocess.Popen([sys.executable,'-u','tool/trai_udt.py'],env=env,cwd=REPO)
            for key,info in studies.items():
                root = folder(key)
                pointer = root/'refresh/current.json'
                dest = root/'fusion_v2'
                if (not info.get('endpoints') or not pointer.exists() or
                        (root/'refresh/stop').exists() or (dest/'stop').exists()):
                    continue
                with sqlite3.connect(ROOT/'coverage.sqlite') as db:
                    count = db.execute('SELECT count(*) FROM tiles').fetchone()[0]
                stamp = (pointer.stat().st_mtime_ns,count)
                if seen.get(key)==stamp:
                    continue
                write(dest/'status.json',dict(phase='Combining',at=time.time()))
                result = subprocess.run([sys.executable,'-u','tool/fusion_v2.py'],
                    env=dict(env,SIGNALSAFE_STUDY=key),cwd=REPO,timeout=1800)
                if not result.returncode:
                    seen[key] = stamp
                write(dest/'status.json',dict(phase='Retry pending' if result.returncode else 'Watching',
                                              at=time.time()))
        except Exception:
            traceback.print_exc()
        time.sleep(90)


if __name__ == '__main__':
    import msvcrt
    ROOT.mkdir(parents=True,exist_ok=True)
    with (ROOT/'scheduler.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        watch()

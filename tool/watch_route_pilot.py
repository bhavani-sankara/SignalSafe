"""Local, restartable route-model refresh. Only published Parquet parts are inputs."""
import csv
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time
import traceback

REPO = Path(__file__).resolve().parents[1]
PARTS = REPO/'data/trai/india/points'
from regional import OUTPUT as OUT
STATE = OUT/'refresh'
ARTIFACTS = ('training_bins.csv','route_predictions.csv','validation.csv','pilot.joblib')
INTERVAL = 300


def stamp():
    return datetime.now(timezone.utc).isoformat(timespec='seconds')


def write_json(path, value):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value,indent=2),encoding='utf8')
    tmp.replace(path)


def load(path):
    return json.loads(path.read_text(encoding='utf8')) if path.exists() else {}


def layers(folder):
    with (folder/'validation.csv').open(newline='') as f:
        return {(row['family'],row['tech']) for row in csv.DictReader(f)}


def publish(stage, output, state, info):
    # Each snapshot is complete before the current pointer changes. Mirror the
    # four original filenames for existing consumers, with rollback on failure.
    if (output/'validation.csv').exists() and not layers(output) <= layers(stage):
        raise ValueError('Candidate lost an existing network layer')
    current = load(state/'current.json')
    old = state/current.get('version','initial')
    if not current and all((output/name).exists() for name in ARTIFACTS):
        old.mkdir(exist_ok=True)
        for name in ARTIFACTS:
            shutil.copyfile(output/name,old/name)
    changed = []
    try:
        for name in ARTIFACTS:
            tmp = output/(name+'.new')
            shutil.copyfile(stage/name,tmp)
            tmp.replace(output/name)
            changed.append(name)
        write_json(state/'current.json', dict(info,version=stage.name,previous=old.name))
    except Exception:
        for name in reversed(changed):
            if (old/name).exists():
                shutil.copyfile(old/name,output/(name+'.new'))
                (output/(name+'.new')).replace(output/name)
            else:
                (output/name).unlink(missing_ok=True)
        raise


def scan():
    from train_route_pilot import WINDOW, pq
    cached = load(STATE/'parts.json')
    index, relevant = {}, []
    for path in sorted(PARTS.glob('*.parquet')):
        stat = path.stat()
        key = [stat.st_size,stat.st_mtime_ns]
        entry = cached.get(path.name)
        if not entry or entry[:2] != key:
            count = pq.read_table(path,columns=['lat'],filters=WINDOW).num_rows
            entry = key+[count]
        index[path.name] = entry
        if entry[2]:
            relevant.append(path)
    if cached.keys()-index.keys():
        raise ValueError('Published TRAI files disappeared. Check the data folder.')
    write_json(STATE/'parts.json',index)
    signature = [(p.name,index[p.name]) for p in relevant]
    return (relevant, sum(entry[2] for entry in index.values()),
            hashlib.sha256(json.dumps(signature).encode()).hexdigest())


def refresh(force=False):
    import check_route_pilot
    from train_route_pilot import measurements, train, raster, REGION, Waiting, DEM
    if REGION:
        if hashlib.sha256((OUT/'route.json').read_bytes()).hexdigest()!=REGION['route_sha256']:
            raise ValueError('Route changed since registration')
        missing = [(y,x) for y,x in REGION['elevation']
                   if not (DEM/f'Copernicus_DSM_COG_10_N{y:02}_00_E{x:03}_00_DEM.tif').exists()]
        if missing:
            raise Waiting(f'Waiting for {len(missing)} elevation tiles')
    files, count, signature = scan()
    current = load(STATE/'current.json')
    status = dict(checked=stamp(),parts=len(files),window_points=count,signature=signature)
    if not force and current.get('signature') == signature and all((OUT/n).exists() for n in ARTIFACTS):
        return dict(status,result='unchanged')
    obs = measurements(files)
    if obs.groupby(['family','tech']).size().max() < 100:
        raise Waiting('Waiting for 100 distinct training bins on one network')
    digest = hashlib.sha256(obs.to_csv(index=False).encode()).hexdigest()
    if not force and current.get('digest') == digest and all((OUT/n).exists() for n in ARTIFACTS):
        write_json(STATE/'current.json',{**current,**status})
        return dict(status,result='unchanged bins')
    stage = Path(tempfile.mkdtemp(prefix='version-',dir=STATE))
    try:
        if REGION:
            write_json(STATE/'status.json',dict(status,result='training',pid=os.getpid()))
        train(obs,stage)
        if REGION:
            write_json(STATE/'status.json',dict(status,result='validating',pid=os.getpid()))
        check_route_pilot.main(stage)
        info = dict(status,validated=stamp(),bins=len(obs),digest=digest)
        with (stage/'validation.csv').open(newline='') as f:
            info['metrics'] = {r['family']+' '+r['tech']:dict(
                method=r['selected'],mae_db=float(r[r['selected']]),supported_km=float(r['supported_km']))
                for r in csv.DictReader(f)}
        if (OUT/'validation.csv').exists() and not layers(OUT)<=layers(stage):
            raise Waiting('Keeping previous model until all existing layers validate')
        publish(stage,OUT,STATE,info)
    finally:
        raster.cache_clear()
    # Keep the current and previous validated sets and the pre-watcher baseline.
    pointer = load(STATE/'current.json')
    for folder in STATE.glob('version-*'):
        if folder.name in (pointer['version'],pointer['previous']) or not folder.is_dir() or folder.is_symlink():
            continue
        for name in ARTIFACTS:
            (folder/name).unlink(missing_ok=True)
        if not any(folder.iterdir()):
            folder.rmdir()
    return dict(info,result='published')


def run(once=False):
    import msvcrt
    from train_route_pilot import Waiting
    STATE.mkdir(parents=True,exist_ok=True)
    with (STATE/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        except OSError:
            if once:
                (STATE/'force').touch()
            print('Watcher already running', '- refresh requested' if once else '')
            return
        stop = STATE/'stop'
        force = STATE/'force'
        stop.unlink(missing_ok=True)
        while True:
            requested = force.exists()
            force.unlink(missing_ok=True)
            try:
                result = refresh(once or requested)
            except Waiting as exc:
                result = dict(checked=stamp(),result='waiting',reason=str(exc))
            except Exception as exc:
                traceback.print_exc()
                result = dict(checked=stamp(),result='failed',error=str(exc))
                if once:
                    raise
            result['pid'] = os.getpid()
            print(json.dumps(result),flush=True)
            write_json(STATE/'status.json',result)
            if result['result'] in ('published','failed'):
                with (STATE/'history.jsonl').open('a',encoding='utf8') as f:
                    print(json.dumps(result),file=f)
            if once:
                return
            deadline = time.monotonic()+(60 if result['result']=='waiting' else INTERVAL)
            while not stop.exists() and not force.exists() and time.monotonic()<deadline:
                time.sleep(5)
            if stop.exists():
                return


if __name__ == '__main__':
    command = sys.argv[1] if len(sys.argv)>1 else 'status'
    if command in ('watch','once'):
        run(command=='once')
    elif command=='stop':
        (STATE/'stop').touch()
    elif command=='status':
        print(json.dumps({k:load(STATE/(k+'.json')) for k in ('status','current')},indent=2))
    else:
        raise SystemExit('Use watch, once, stop or status')

"""Telangana download counts and independent V4 training handoff."""
from functools import lru_cache
import time
import traceback

from collection_progress import TRAI, connect, read
from study import BASE, write
from trai_india import state_filter

BOUNDARY = TRAI / 'telangana.geojson'
ROOT = BASE / 'v4' / 'telangana'
filter_for = lru_cache(maxsize=1)(state_filter)


def counts():
    with connect(TRAI / 'queue.sqlite') as db:
        db.create_function('in_state', 3, filter_for(BOUNDARY))
        rows = db.execute("""select z,state,count(*),sum(points),count(payload)
            from jobs where z>=10 and in_state(z,x,y) group by z,state""").fetchall()
    result = dict(done=0, pending=0, failed=0, readings=0, buffered=0)
    levels = {}
    for z, state, n, points, buffered in rows:
        result[{'todo':'pending','failed':'failed'}.get(state,'done')] += n
        result['readings'] += points
        result['buffered'] += buffered
        levels.setdefault(z,{})[state] = n
    result['total'] = result['done'] + result['pending'] + result['failed']
    result['levels'] = levels
    return result


def projected_left(levels, prior):
    """Nonempty parents enqueue four children. Early z15 samples overlap them."""
    expected = 0
    left = 0
    for z in range(10,16):
        row = levels.get(z,{})
        checked = row.get('done',0) + row.get('empty',0)
        known = sum(row.values())
        remaining = max(known,expected) - checked
        left += remaining
        # Smooth the first few checks with nationwide data at this zoom.
        fraction = (row.get('done',0) + 50*prior.get(z,0))/(checked+50)
        expected = 4*(row.get('done',0) + fraction*remaining)
    return round(left)


def dashboard(drive):
    from collection_progress import progress
    state = counts()
    levels = state['levels']
    with connect(TRAI/'queue.sqlite') as db:
        prior = dict(db.execute("""select z,avg(state='done') from jobs
            where z between 10 and 14 and state in ('done','empty') group by z"""))
    discovering = any(v.get('todo') for z,v in levels.items() if z<15)
    left = projected_left(levels,prior) if discovering else state['pending']
    phase = read(ROOT/'status.json',{}).get('phase','Waiting for training')
    detail = f"{state['pending']:,} queued · {state['readings']:,} tile readings"
    if state['failed']:
        detail += f" · {state['failed']:,} failed"
    rate = drive['hourly']
    row = progress('Telangana drive tests',state['done'],state['total'],detail,rate,
                   drive['status'] != 'Stopped',state['failed'],drive['status']=='Retry delay')
    if state['failed'] and not state['pending']:
        row.update(status='Needs retry',seconds=None)
    elif row['seconds'] and rate:
        row['seconds'] = round(left*3600/rate)
    return dict(row,training=phase,pending=state['pending'],readings=state['readings'],
                projected=left,discovering=discovering)


def fit(files, final):
    import pyarrow.parquet as pq
    import shapely as sh
    from v4_train import run
    write(ROOT/'status.json', dict(phase='Selecting Telangana readings',at=time.time()))
    shape = sh.from_geojson(BOUNDARY.read_bytes())
    sh.prepare(shape)
    west,south,east,north = shape.bounds

    def inside(d):
        return d.loc[sh.intersects_xy(shape,d.lng.to_numpy(),d.lat.to_numpy())].copy()

    data = pq.read_table(files,columns=['family','tech','lat','lng','stamp','dbm'],
        filters=[('lat','>=',south),('lat','<=',north),('lng','>=',west),('lng','<=',east)])
    frame = inside(data.to_pandas())
    if frame.empty:
        raise ValueError('No in-state drive tests')
    path = ROOT / f'observations-{time.time_ns()}.parquet'
    frame.to_parquet(path,index=False,engine='pyarrow')
    run(dict(final=final,files=len(files),observations=len(frame)),
        root=ROOT,region=(path,inside))


def check():
    from v4_data import SOURCE
    current = read(ROOT/'current.json',{})
    if current.get('inputs',{}).get('final'):
        return True
    state = counts()
    ready = state['total'] and state['done']==state['total'] and not state['buffered']
    if ready:
        # Freeze the required batches once. Later India-only batches must not delay training.
        manifest = ROOT/'required.json'
        if not manifest.exists():
            write(manifest,sorted(p.name for p in (TRAI/'points').glob('*.parquet')))
        files = [SOURCE/name for name in read(manifest)]
        remaining = sum(not p.exists() for p in files)
        if remaining or not files:
            write(ROOT/'status.json',dict(phase='Preparing final batches',remaining=remaining,at=time.time()))
            return False
        fit(files, True)
        return True
    if not current:
        fit(sorted(SOURCE.glob('*.parquet')), False)
    write(ROOT/'status.json',dict(phase='Preliminary model trained',at=time.time()))
    return False


if __name__ == '__main__':
    import msvcrt
    ROOT.mkdir(parents=True,exist_ok=True)
    with (ROOT/'worker.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        while not any((ROOT/f).exists() for f in ('pause','stop')):
            try:
                if check():
                    write(ROOT/'status.json',dict(phase='Final model trained',at=time.time()))
                    break
            except Exception:
                traceback.print_exc()
                write(ROOT/'status.json',dict(phase='Training retry pending',at=time.time()))
            time.sleep(60)

"""One-time handoff from the nationwide downloads to the locked V4 worker."""
import collection_progress as progress
from study import BASE, write

ROOT = BASE/'v4'
REQUEST = ROOT/'train-after-downloads.json'
PAUSE = ROOT/'pause-training'


def arm():
    # A later manual pause must override this request.
    write(REQUEST, dict(pause_ns=PAUSE.stat().st_mtime_ns))


def incomplete(s):
    # Unavailable tiles have no data at the source. Review files were saved.
    if set(s['maps']) != set(progress.OPS):
        return 'operator inventory'
    for name, counts in s['maps'].items():
        if not sum(counts.values()) or any(n and state not in
                ('cached','unavailable','review') for state,n in counts.items()):
            return name + ' map downloads'
    if not s['grid'] or any(tile[2] != 8 for tile in s['grid']):
        return 'national grid'
    if s['survey']['total'] != 4*len(s['grid']):
        return 'user-test inventory'
    if s['trees'].get('pending') or s['trees'].get('errors'):
        return 'vegetation downloads'
    for row in progress.report(set(),snapshot=s)['sources']:
        if not row['total'] or row['done'] != row['total']:
            return row['name']
    return None


def waiting_for():
    # Avoid a full inventory scan while discovery is still expanding the queue.
    with progress.connect(progress.TRAI/'queue.sqlite') as db:
        if db.execute("select 1 from jobs where state='todo' limit 1").fetchone():
            return 'drive-test downloads'
        if db.execute("select 1 from jobs where payload is not null limit 1").fetchone():
            return 'final drive-test batch'
    s = progress.sample(record=False)
    reason = incomplete(s)
    if reason:
        return reason
    # The evidence worker processes immutable batches on a separate schedule.
    raw = {p.name:p for p in (progress.TRAI/'points').glob('*.parquet')}
    prepared = {p.name for p in (BASE/'operator_india/observations').glob('*.parquet')}
    if not raw or raw.keys() != prepared:
        return 'prepared drive-test observations'
    import pyarrow.parquet as pq
    if not s['points'] or sum(pq.read_metadata(p).num_rows for p in raw.values()) != s['points']:
        return 'matching drive-test row counts'
    return None


def release():
    """Called only under train.lock. Keep the pause in place on any error."""
    request = progress.read(REQUEST)
    if not request or not PAUSE.exists() or request['pause_ns'] != PAUSE.stat().st_mtime_ns:
        return 'manual pause'
    reason = waiting_for()
    if reason:
        return reason
    if ((ROOT/'stop').exists() or progress.read(REQUEST) != request
            or PAUSE.stat().st_mtime_ns != request['pause_ns']):
        return 'manual pause'
    PAUSE.unlink()
    return None

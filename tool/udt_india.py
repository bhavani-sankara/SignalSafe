"""India survey. TRAI bundles zoom-15 H3 cells with lower zoom geometries."""
import json, sqlite3, time, traceback
from study import BASE,write
from trai_udt import ROOT,URL,FAMILIES,decode,requests
from trai_india import xyz

DIR=BASE/'v4'
DB=DIR/'udt.sqlite'

def setup(db):
    db.executescript("""
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS jobs(id INTEGER PRIMARY KEY,op TEXT,x INTEGER,y INTEGER,
      done INTEGER DEFAULT 0, UNIQUE(op,x,y));
    CREATE INDEX IF NOT EXISTS pending ON jobs(done,id);
    CREATE TABLE IF NOT EXISTS cells(family TEXT,h3 TEXT,tech TEXT,center_lat REAL,
      center_lng REAL,n INTEGER,signal REAL,p50 REAL,PRIMARY KEY(family,h3,tech));
    """)
    with sqlite3.connect((BASE/'operator_india/land.sqlite').as_uri()+'?mode=ro',uri=True) as land:
        tiles=land.execute("select x,y from jobs where op='airtel' and tech='4G' order by id").fetchall()
    with db:
        db.executemany('insert or ignore into jobs(op,x,y) values(?,?,?)',
                       [(op,x,y) for x,y in tiles for op in FAMILIES])
    return db.execute('select count(*) from jobs').fetchone()[0]

def compare(db):
    checked=set(db.execute('select op,x,y from jobs where done=1'))
    ops={v:k for k,v in FAMILIES.items()}
    with sqlite3.connect((ROOT/'coverage.sqlite').as_uri()+'?mode=ro',uri=True) as r:
        keys=[(f,c,t) for f,c,t,y,x in r.execute('select family,h3,tech,center_lat,center_lng from cells')
              if (ops[f],*xyz(y,x,10)) in checked]
    return len(keys),sum(bool(db.execute('select 1 from cells where family=? and h3=? and tech=?',k).fetchone()) for k in keys)

def main():
    db=sqlite3.connect(DB)
    total=setup(db)
    session=requests.Session()
    session.headers['User-Agent']='SignalSafe India coverage research/1.0'
    failures=0
    checks=compare(db)
    def report(phase,delay=0):
        write(DIR/'survey.json',dict(phase=phase,total=total,at=time.time(),retry=time.time()+delay if delay else 0,
            checked=db.execute('select count(*) from jobs where done=1').fetchone()[0],
            rows=db.execute('select count(*) from cells').fetchone()[0],compared=checks[0],matched=checks[1]))
    while not (DIR/'stop').exists():
        if (DIR/'pause-udt').exists() or (ROOT/'pause').exists():
            report('Paused')
            time.sleep(60)
            continue
        job=db.execute('select id,op,x,y from jobs where done=0 order by id limit 1').fetchone()
        if not job:
            checks=compare(db)
            report('Survey complete')
            return
        i,op,x,y=job
        try:
            time.sleep(2)
            r=session.get(f'{URL}/{op}-coverage/10/{x}/{y}.pbf',timeout=(10,45))
            if r.status_code in (401,403):
                (DIR/'pause-udt').touch()
                report('Access denied')
                return
            r.raise_for_status()
            if r.status_code!=204 and not r.content:
                raise ValueError('Unexpected empty body')
            rows=list(decode(r.content,op,fine_only=True))
            with db:
                db.executemany('insert or ignore into cells values(?,?,?,?,?,?,?,?)',rows)
                db.execute('update jobs set done=1 where id=?',(i,))
            if i<=50 or i%100==0:
                checks=compare(db)
            report('Collecting')
            failures=0
        except Exception:
            traceback.print_exc()
            failures+=1
            delay=min(1800,15*2**min(7,failures))
            if 'r' in locals() and r.status_code==429:
                wait=r.headers.get('Retry-After','')
                delay=max(900,delay,int(wait) if wait.isdigit() else 0)
            report('Retry pending',delay)
            time.sleep(delay)

if __name__=='__main__':
    import msvcrt
    DIR.mkdir(parents=True,exist_ok=True)
    with (DIR/'survey.lock').open('a+b') as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        main()

"""Local Indian place search. GeoNames IN extract, CC BY 4.0."""
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import unicodedata
import zipfile

ROOT = Path(__file__).resolve().parents[1]
INDEX = ROOT/'data/india/places.sqlite'
ARCHIVE = ROOT/'build/places/IN.zip'


def normalize(text):
    return ' '.join(''.join(c for c in unicodedata.normalize('NFKD', text.casefold())
                            if not unicodedata.combining(c)).split())


def build():
    if not ARCHIVE.exists():
        import requests
        ARCHIVE.parent.mkdir(parents=True, exist_ok=True)
        response = requests.get('https://download.geonames.org/export/dump/IN.zip',timeout=90)
        response.raise_for_status()
        ARCHIVE.write_bytes(response.content)
    INDEX.parent.mkdir(parents=True,exist_ok=True)
    tmp = INDEX.with_suffix('.building')
    with zipfile.ZipFile(ARCHIVE) as archive, closing(sqlite3.connect(tmp)) as db:
        db.executescript("""
        drop table if exists names;
        drop table if exists places;
        create table places(id integer primary key,name,lat real,lon real,state,district,pop integer);
        create table names(term text,id integer,primary key(term,id)) without rowid;
        """)
        for line in archive.open('IN.txt'):
            v = line.decode().split('\t')
            if v[7] in ('ADM1','ADM2'):
                continue
            if v[6]!='P' and v[7] not in ('AIRP','RSTN'):
                continue
            lat,lon = map(float,v[4:6])
            if not (6<=lat<=38 and 68<=lon<=98):
                continue
            db.execute('insert into places values(?,?,?,?,?,?,?)',
                       (v[0],v[1],lat,lon,v[10],v[11],v[14]))
            aliases = {normalize(n) for n in [v[1],v[2],*v[3].split(',')] if len(n)>=2}
            db.executemany('insert or ignore into names values(?,?)',((n,v[0]) for n in aliases))
        db.execute('create table if not exists areas(code primary key,name)')
        db.execute('delete from areas')
        for line in archive.open('IN.txt'):
            v=line.decode().split('\t')
            if v[7] in ('ADM1','ADM2'):
                code=v[10] if v[7]=='ADM1' else v[10]+'.'+v[11]
                db.execute('insert or replace into areas values(?,?)',(code,v[1]))
        db.commit()
        print(db.execute('select count(*) from places').fetchone()[0],'indexed places')
    tmp.replace(INDEX)


def search(query):
    q=normalize(query[:120])
    if re.fullmatch(r'\d{1,2}(?:\.\d+)?\s*,\s*\d{1,2}(?:\.\d+)?',q):
        lat,lon = map(float,q.split(','))
        if 6<=lat<=38 and 68<=lon<=98:
            return [dict(name=f'{lat:.5f}, {lon:.5f}',lat=lat,lon=lon,detail='Coordinates')]
    if len(q)<2 or not INDEX.exists():
        return []
    with closing(sqlite3.connect(INDEX.as_uri()+'?mode=ro',uri=True)) as db:
        rows = db.execute("""
            with hits as (select id,min(term!=?) partial from names
              where term>=? and term<? group by id)
            select p.name,p.lat,p.lon,s.name,d.name from hits h join places p on p.id=h.id
            left join areas s on s.code=p.state
            left join areas d on d.code=p.state||'.'||p.district
            order by h.partial,p.pop desc,length(p.name),p.id limit 8
        """,(q,q,q+chr(0x10ffff))).fetchall()
    return [dict(name=n,lat=y,lon=x,detail=', '.join(v for v in (district,state) if v))
            for n,y,x,state,district in rows]


if __name__=='__main__':
    build()

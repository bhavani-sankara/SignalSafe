"""OpenStreetMap India telecom features, © OSM contributors, ODbL."""
import sys,json,re,time
from study import BASE,write
from india_elevation import ROOT as DEM
sys.path.append(str(BASE.parents[1]/'build/india-deps'))
import osmium as osm
ROOT=BASE/'tower_updates'
def scan(source):
    tags=osm.filter.TagFilter(('tower:type','communication'),('communication:mobile_phone','yes'),
          ('communication:mobile_phone:5G','yes'),('communication:mobile_phone:5g','yes'),
          ('telecom','antenna'),('man_made','communications_tower'))
    rows=[]
    ways=[]
    for obj in osm.FileProcessor(str(source),osm.osm.NODE|osm.osm.WAY).with_filter(tags):
        t=dict(obj.tags)
        if t.get('communication:mobile_phone')=='no' or any(k in t for k in ['abandoned','disused','demolished']):continue
        nr=any(k.lower() in ('communication:mobile_phone:5g','communication:mobile_phone:nr') and v.lower()=='yes'
               for k,v in t.items()) or bool(re.search(r'\b(5g|nr)\b',t.get('communication:mobile_phone',''),re.I))
        label=' '.join(t.get(k,'') for k in ['operator','network','brand']).lower()
        ops=sorted(set('vi' if k in ['vodafone','idea'] else k for k in re.findall(r'\b(jio|airtel|bsnl|vi|vodafone|idea)\b',label)))
        info=dict(id=('n' if obj.is_node() else 'w')+str(obj.id),edit=str(obj.timestamp.date()),
                  mobile=nr or t.get('communication:mobile_phone')=='yes',nr=nr,operators=ops)
        if obj.is_node():
            if obj.location.valid():rows.append(dict(info,lat=obj.location.lat,lon=obj.location.lon))
        else: ways.append((info,{n.ref for n in obj.nodes}))
    if ways:
        wanted=osm.filter.IdFilter(ref for _,refs in ways for ref in refs)
        pts={n.id:(n.location.lat,n.location.lon) for n in osm.FileProcessor(str(source),osm.osm.NODE).with_filter(wanted) if n.location.valid()}
        for info,refs in ways:
            if refs and refs<=pts.keys():
                y,x=[(min(v)+max(v))/2 for v in zip(*(pts[k] for k in refs))]
                rows.append(dict(info,lat=y,lon=x))
    return rows

if __name__=='__main__':
    ROOT.mkdir(exist_ok=True)
    name=json.loads((BASE/'cells/osm-mobile.json').read_bytes())['source']
    rows=scan(DEM.parent/name)
    if not rows:raise ValueError('Empty map extract')
    write(ROOT/'osm.json',dict(at=time.time(),source=name,rows=rows))
    print(len(rows),sum(r['mobile'] for r in rows),sum(r['nr'] for r in rows))

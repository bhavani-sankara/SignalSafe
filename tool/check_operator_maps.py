"""Offline feasibility check for BSNL 4G operator predictions. Never writes to models."""
import csv
import json
import numpy as np
import shapely as sh
from route_pilot import route
from study import BASE, PILOT, folder

DIR = BASE/'operator_audit'


def check(key, regions):
    km,lat,lon = route(.025,folder(key))
    points = sh.points(lon,lat)
    road = sh.STRtree(points)
    masks = {}
    for region in regions:
        data = json.loads((DIR/f'{region}_4g.geojson').read_bytes())
        assert data['crs']['properties']['name'].endswith('CRS84')
        assert all(float(f['properties']['THRESHOLD'])==-110 for f in data['features'])
        polygons = sh.get_parts(sh.from_geojson(json.dumps(data)))
        polygons = sh.get_parts(polygons)
        ids = np.unique(sh.STRtree(polygons).query(points)[1])
        selected = polygons[ids]
        mask = np.zeros(len(points),bool)
        bad = ~sh.is_valid(selected)
        print(region, len(ids),'candidate polygons,',int(bad.sum()),'invalid')
        for poly in selected:
            if not sh.is_valid(poly):
                # Handle rounded, collapsed rings without treating linework as coverage.
                poly = sh.make_valid(poly,method='structure',keep_collapsed=False)
            if sh.is_empty(poly) or sh.area(poly)==0:
                continue
            mask[road.query(poly,predicate='covers')] = True
        masks[region] = mask
    hit = np.logical_or.reduce(list(masks.values()))
    with (DIR/f'{key}_bsnl_4g.csv').open('w',newline='') as f:
        w = csv.writer(f)
        w.writerow(['km','lat','lng','operator','tech','threshold_dbm','polygon_match','matched_regions'])
        for i in range(len(km)):
            w.writerow([round(km[i],5),lat[i],lon[i],'BSNL','4G',int(-110),int(hit[i]),
                        '|'.join(k for k,m in masks.items() if m[i])])
    length = np.diff(km)
    matched = hit[1:] & hit[:-1]
    print(key,len(km),hit.sum(),round(length[matched].sum(),3),'km with both samples in polygon',
          'after 25.5 km',round(length[matched & (km[:-1]>=25.5)].sum(),3))


if __name__=='__main__':
    check(PILOT,['telangana','andhrapradesh'])
    check('bengaluru-mysuru',['karnataka'])

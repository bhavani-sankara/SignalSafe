"""Offline sanity checks and UDT overlap audit for current studies."""
import json
import sqlite3
import h3
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from study import catalog, folder
from terrain_engine import obstruction
from trai_udt import ROOT


def main():
    peak, blocked = obstruction(np.array([[100,100,100],[100,140,100]]))
    assert np.allclose(peak,[-15.75,24.25]) and list(blocked)==[0,1]
    with sqlite3.connect(f'file:{ROOT.as_posix()}/coverage.sqlite?mode=ro',uri=True) as db:
        cells = pd.read_sql_query("""SELECT DISTINCT h3,center_lat,center_lng FROM cells
            WHERE tech IN ('4G','5G') AND p50 BETWEEN -150 AND -30""",db)
    assert all(h3.get_resolution(c)==10 for c in cells.h3)
    print(len(cells),'distinct usable UDT cells across operators')
    for key in catalog()[0]:
        root = folder(key)
        pointer = root/'refresh/current.json'
        if not pointer.exists():
            continue
        version = json.loads(pointer.read_bytes())['version']
        path = root/'terrain_v2'/version
        if not path.exists():
            continue
        scores = pd.read_csv(path/'validation.csv')
        print(key, scores.held_out.sum(), 'weighted MAE pilot, pilot blend, terrain blend',
              np.average(scores[['pilot_mae','pilot_blend','terrain_blend']],
                         axis=0,weights=scores.held_out).round(4))
        df = pd.read_csv(path/'route_predictions.csv')
        assert df.estimated_dbm.isna().equals(df.nearest_bin_km>1)
        pilot = pd.read_csv(root/'refresh'/version/'route_predictions.csv')
        keys = ['family','tech','km']
        df['km'] = df.km.round(6)
        assert df.set_index(keys).estimated_dbm.isna().sort_index().equals(
            pilot.set_index(keys).estimated_dbm.isna().sort_index())
        road = df.groupby('km').agg(lat=('lat','first'),lng=('lng','first'),
            idt_supported=('estimated_dbm','count')).reset_index()
        scale = [111,111*np.cos(np.radians(road.lat.mean()))]
        road['nearest_udt_center_km'] = cKDTree(
            cells[['center_lat','center_lng']].to_numpy()*scale
        ).query(road[['lat','lng']].to_numpy()*scale)[0]
        gap = road.idt_supported==0
        print('unsupported samples with UDT center within 250 m',
              (gap & (road.nearest_udt_center_km<=.25)).sum(),'of',gap.sum())
        road.to_csv(path/'udt_overlap.csv',index=False)


if __name__ == '__main__':
    main()

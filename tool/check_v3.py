"""Offline checks for the local V3 environment, including a synthetic future route."""
import json
import tempfile
from pathlib import Path
from unittest.mock import patch
import numpy as np
import pandas as pd
from study import catalog, folder
from terrain_v3 import region_profile, auxiliary, intervals
from v3_corridor import corridor, schedule, xyz
from operator_maps import classify, compare, raster_url, pixels, sample, regions, route_tiles


def check():
    assert route_tiles([[-100,20],[100,20]],2)==[(0,1),(1,1),(2,1),(3,1)]
    assert pixels(np.array([[0.,0.]]),1).tolist()==[[256,256]]
    base = 'https://www.myvi.in/vicoverage/base/cdn/v1/dist/vi/base_20261124_104053/4g'
    assert raster_url('vi','4G',11,6,{'4g':{'tile_url':base}},4)==base+'/4/11/9.png'
    assert raster_url('jio','4G',2945,1862,{},12).endswith('/12/1862/2945.png')
    assert raster_url('airtel','4G',2945,1862,{},12).endswith('/12/1862/2945')
    rgba = np.array([[129,0,129,125],[0,0,0,0],[129,0,129,31],[115,115,115,255],
                     [152,152,152,255]],dtype=np.uint8)
    assert np.allclose(classify('airtel','4G',rgba),[1,0,np.nan,np.nan,np.nan],equal_nan=True)
    assert np.allclose(classify('vi','4G',rgba),[np.nan,np.nan,np.nan,1,0],equal_nan=True)
    assert np.isnan(sample({},'bsnl','4G',np.array([[17.,78.]]))).all()
    assert compare(np.array([1,0,np.nan]),np.array([-110,-111,-120]))['balanced']==1
    assert compare(np.array([1]),np.array([-90]))['balanced'] is None
    assert 'rajasthan' in regions(np.array([[26.9124,75.7873]]))
    with tempfile.TemporaryDirectory() as tmp:
        y,x = 16.5,78.7
        center = xyz(y,x,15)
        with patch('v3_corridor.folder',return_value=Path(tmp)),patch('v3_corridor.route',
              return_value=([0],[y],[x])):
            plan = corridor('future',dict(tiles=[center]))
        full = {center,*plan['extra']}
        for angle in np.linspace(0,2*np.pi,90):
            assert xyz(y+np.sin(angle)/111,x+np.cos(angle)/106,15) in full
        jobs = schedule([plan,plan],set())
        assert len(jobs)==4*(len(plan['extra'])+len(plan['regional']))
        assert not schedule([plan],set(jobs))
    a = region_profile('jio','4G',[[(8,'a'),(7,'b')],[(7,'x')]],
                       {('jio','4G','a'):(-96,1),('jio','4G','b'):(-105,20)})
    assert list(a[0])==[8,-96,1] and np.isnan(a[1,1])
    p = pd.DataFrame(columns=['tile_y','tile_x','avg_d_kbps','avg_u_kbps','avg_lat_ms','tests'])
    assert auxiliary(np.zeros((1,2)),p,np.empty((0,2))).speed_tile.sum()==0
    checked = 0
    for key in catalog()[0]:
        home = folder(key)/'v3'
        if not (home/'current.json').exists():
            continue
        summary = json.loads((home/'current.json').read_bytes())
        if not summary['layers']:
            continue
        data = pd.read_csv(home/summary['folder']/'predictions.csv')
        for name,entry in summary.get('operators',{}).items():
            assert entry['tested']==sum(entry[k] for k in ('tp','tn','fp','fn'))
            assert 0<=entry['gap']<=entry['positive']<=entry['sampled']<=summary['total']
            if entry['used']:
                assert entry['tested']>=30 and entry['balanced']>.5 and entry['after']<entry['before']
        old,allowed = [],[]
        for (f,t),g in data.groupby(['family','tech']):
            score = summary['layers'][f+' '+t]
            if not score['passed']:
                assert g.loc[~g.idt,'estimated_dbm'].isna().all()
            assert set(g.regional_res.unique())<={0,6,7,8}
            old.append(intervals(g.idt.to_numpy()))
            allowed.append(intervals(g.estimated_dbm.notna().to_numpy()))
        length = np.diff(g.km)
        assert abs(length[np.any(allowed,axis=0)&~np.any(old,axis=0)].sum()-summary['recovered'])<.001
        assert max(summary['speed_gap'],summary['regional_gap'])<=summary['missing']
        if summary.get('map_scope')=='route':
            plan = json.loads((home/'operators.json').read_bytes())
            road = pd.read_csv(home/'operator_samples.csv')
            assert set(map(tuple,pixels(road[['lat','lng']].to_numpy())//256))<=set(map(tuple,plan['tiles']))
            audit = pd.read_csv(home/'map_intervals.csv')
            match = np.any([intervals(road[k].to_numpy()==1) for k in summary['operators']
                            if not k.startswith('bsnl ')],axis=0)
            assert np.array_equal(audit.raster_positive,match)
            assert abs(length[match & ~np.any(old,axis=0)].sum()-summary['raster_gap'])<.001
        checked += 1
        print(key,'passed',len(data),'rows')
    assert checked>0


if __name__=='__main__':
    check()

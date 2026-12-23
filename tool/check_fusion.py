"""Local regression checks with the pilot Python dependencies and real snapshots."""
import json
import numpy as np
import pandas as pd
from fusion_v2 import merge_bins, intervals, SCALE
from study import catalog, folder


def check():
    p = np.array([[1.01,2.01]])
    cells = pd.DataFrame(np.array([[1.04,2.03],[2.04,3.01],[2.12,3.03]])/SCALE,
                         columns=['lat','lng'])
    cells['dbm'] = [-130,-80,-90]
    points,y = merge_bins(p,np.array([-91]),cells)
    assert list(y)==[-91,-85] and np.allclose(points[0],p[0])
    assert list(intervals(np.array([True,False,True,True])))==[False,False,True]
    count = 0
    for key in catalog()[0]:
        dest = folder(key)/'fusion_v2'
        if not (dest/'current.json').exists():
            continue
        summary = json.loads((dest/'current.json').read_bytes())
        run = dest/summary['folder']
        assert json.loads((run/'summary.json').read_bytes())==summary
        d = pd.read_csv(run/'route_predictions.csv')
        for (family,tech),group in d.groupby(['family','tech']):
            score = summary['layers'][family+' '+tech]
            assert not score['passed'] or (score['gap_held']>=30 and score['held']>=30)
            valid = group.idt | (group.candidate & score['passed'])
            assert group.estimated_dbm.notna().equals(valid)
        assert 0<=summary['recovered']<=summary['potential']<=summary['missing']
        assert abs(summary['remaining']+summary['recovered']-summary['missing'])<.0002
        print(key,summary['runs'],summary['missing'],summary['nearby'],summary['potential'],
              summary['recovered'],sum(s['udt'] for s in summary['layers'].values()))
        count += 1
    assert count, 'No completed V2 runs'


if __name__=='__main__':
    check()

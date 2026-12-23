"""Check local model outputs with the same Python environment as training."""
import joblib
import numpy as np
import pandas as pd

from train_route_pilot import OUT, SUPPORT, route, xy, interpolate, features


def main(output=OUT):
    if not __debug__:
        raise RuntimeError('Run validation without Python optimization')
    road = pd.read_csv(output/'route_predictions.csv')
    report = pd.read_csv(output/'validation.csv')
    bundle = joblib.load(output/'pilot.joblib')
    assert set(zip(report.family,report.tech)) == set(bundle) == set(road.groupby(['family','tech']).groups)
    scores = report[['median','idw','trees','blend']]
    assert np.isfinite(scores).all().all() and (scores>=0).all().all()
    assert (report.held_out>=30).all() and (report.blocks>=5).all()
    assert (report.held_out<=report.bins).all()
    km, lat, lon = route()
    assert len(road) == len(km)*len(bundle)
    assert len(report) == len(bundle)
    assert road.cell.str.len().eq(6).all()
    assert road.elevation_m.between(-500,9000).all()
    for key, group in road.groupby(['family','tech']):
        for column,expected in [('km',km),('lat',lat),('lng',lon)]:
            np.testing.assert_allclose(group[column],expected,rtol=0,atol=1e-6)
        state = bundle[key]
        row = report[(report.family==key[0]) & (report.tech==key[1])].iloc[0]
        assert row.selected == state['method'] and row.bins == len(state['values'])
        assert row[row.selected] <= row['median']
        q = xy(pd.DataFrame(dict(lat=lat,lng=lon)))
        local,dist = interpolate(state['points'],state['values'],q)
        tree = state['model'].predict(features(q,state['sites']))
        estimates = dict(idw=local,trees=tree,blend=(local+tree)/2,
                         median=np.full(len(km),np.median(state['values'])))
        mask = dist<=SUPPORT
        np.testing.assert_allclose(group.nearest_bin_km,dist,rtol=0,atol=1e-6)
        assert abs(row.supported_km-np.diff(km)[mask[1:] & mask[:-1]].sum()) <= .0051
        assert group.method[mask].eq(state['method']).all()
        assert (group.method.eq('unknown').to_numpy()==~mask).all()
        assert group.estimated_dbm[~mask].isna().all()
        np.testing.assert_allclose(group.estimated_dbm[mask],
                                   estimates[state['method']][mask],rtol=0,atol=1e-6)
        assert group.estimated_dbm[mask].between(-150,-30).all()
    print('Verified',len(road),'rows and',len(bundle),'models against the saved route.')


if __name__ == '__main__':
    main()

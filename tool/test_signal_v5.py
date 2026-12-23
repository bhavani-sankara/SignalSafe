import unittest
import pandas as pd
import numpy as np
from signal_v5 import detect, tune_threshold, upgrade, score, passes, summarize, OPS, paired, reliability


class V5(unittest.TestCase):
    def road(self):
        return pd.DataFrame([dict(km=k,family=op,tech=t,observed=True,repeat=False,
            trial=False,operator_mask=1,risk=True,raw_trial_dbm=-114,trial_dbm=np.nan)
            for op in OPS for t in ['4G','5G'] for k in [0.,.25,.5]])

    def test_requires_every_carrier_and_consecutive_points(self):
        f=self.road()
        self.assertEqual(summarize(f)['allWeakKm'],.5)
        self.assertEqual(summarize(f[f.family!='vi'])['allWeakKm'],0)
        f.loc[(f.family=='vi')&(f.tech=='5G')&(f.km==.25),'risk']=False
        self.assertEqual(summarize(f)['allWeakKm'],0)

    def test_handset_comparison_matches_network_and_position(self):
        held=pd.DataFrame(dict(layer=['vi 4G','jio 4G'],km=[.25,2.],pred=[-100,-90],dbm=[-115,-90]))
        result=paired(self.road(),held)
        self.assertEqual(result['n'],1)
        self.assertEqual(result['v5']['mae'],1)
        self.assertEqual(result['v3']['mae'],15)

    def test_no_weak_examples_no_pass(self):
        p=np.full(101,-90.)
        self.assertFalse(passes(score(p,p,p< -110),score(p,p,p< -110)))

    def test_false_strong_and_alarms_are_distinct(self):
        s=score(np.array([-115,-110,-90]),np.array([-95,-110,-90]),np.array([False,True,False]))
        self.assertEqual(s['falseStrong'],1)
        self.assertEqual(s['falseAlarm'],.5)
        self.assertEqual(s['detected'],0)

    def test_tied_scores_do_not_exceed_calibration_budget(self):
        scores=np.array([.99,.8,.8,.1,.1,.1])
        y=np.full(6,-90.)
        cut=tune_threshold(scores,y,y,cap=.34)
        self.assertEqual(int((scores>=cut).sum()),1)

    def test_sparse_detector_preserves_regression_and_ignores_test_labels(self):
        x=np.zeros((60,2))
        y=np.full(60,-90.)
        p=np.linspace(-120,-60,60)
        cal=np.arange(60)<45
        old=(None,None,None)
        model=upgrade(old,x,y,cal,p)
        y[~cal]=-140
        self.assertEqual(model,upgrade(old,x,y,cal,p))
        prob,flag=detect(model,x,p)
        self.assertTrue(np.isnan(prob).all())
        self.assertTrue(flag[p< -110].all())

    def test_health_check_rejects_misdirected_response(self):
        from route_health import check
        from unittest.mock import patch
        with patch('route_health.requests.post') as post:
            res=post.return_value
            res.status_code=200
            res.elapsed.total_seconds.return_value=.3
            route=dict(points=[[17.,78.],[16.,79.]],steps=[{}],distanceKm=190,durationMin=200)
            res.json.return_value=dict(routes=[route],provider='Geoapify')
            self.assertTrue(check('https://example.com','fake',(17.,78.),(16.,79.))['ok'])
            self.assertFalse(check('https://example.com','fake',(17.,78.),(19.,79.))['ok'])

    def test_confidence_ignores_test_labels(self):
        y=np.r_[np.full(30,-120.),-90.]
        precision=reliability(y,np.full(31,-115.),np.zeros(31),np.arange(31)<30)
        self.assertEqual(precision,{0:1.})

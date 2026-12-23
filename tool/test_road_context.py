import unittest
import numpy as np
from local_signal import between
from road_context import calibrate_trial,neighbours

class Trial(unittest.TestCase):
    def test_extension_needs_consistent_anchors(self):
        x=np.array([[-.3,0,110,5,0],[.7,0,112,3,0],[.8,0,110,5,0]])
        q=np.array([[0.,0,110,4,0]])
        y=np.array([-90.,-92.,-89.])
        self.assertTrue(np.isnan(between(x,y,q)[0]))
        self.assertTrue(np.isfinite(between(x,y,q,True)[0]))
        self.assertTrue(np.isnan(between(x[:2],y[:2],q,True)[0]))
        y[2]=-120
        self.assertTrue(np.isnan(between(x,y,q,True)[0]))
    def test_no_target_in_gap(self):
        km=np.arange(80.)
        f=np.zeros((80,20))
        y=np.full(80,-100.)
        keep=(km<20)|(km>60)
        a=neighbours(km,f,y,keep,y.copy(),km*0)
        baseline=y.copy()
        y[~keep]=-130
        b=neighbours(km,f,y,keep,baseline,km*0)
        np.testing.assert_allclose(a,b)
    def test_no_calibration_no_change(self):
        p=np.linspace(-115,-80,50)
        risk=np.ones(50)*.2
        result,r,settings=calibrate_trial(p,p+4,risk,risk*2,p,np.zeros(50,bool))
        np.testing.assert_equal(result,p)
        np.testing.assert_equal(r,risk)
        self.assertEqual(settings['weight'],0)

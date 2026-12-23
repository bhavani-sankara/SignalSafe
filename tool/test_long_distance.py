import unittest
import numpy as np
import pandas as pd
import long_distance as g

class LongDistance(unittest.TestCase):
    def test_full_windows_and_buffer_on_bends(self):
        km=np.arange(0,107,.25)
        xy=np.c_[np.minimum(km,107-km),km*0]
        for length in g.LENGTHS:
            seen=np.zeros(len(km),int)
            for hide,keep in g.folds(km,xy,length):
                seen+=hide
                self.assertFalse((hide&keep).any())
                if keep.any():
                    self.assertGreater(g.cKDTree(xy[hide]).query(xy[keep])[0].min(),.625)
            np.testing.assert_equal(seen,(km<length*int(km[-1]//length)).astype(int))

    def test_position_separation(self):
        d=pd.DataFrame(dict(role=['train','test','test','calibration'],source=['IDT']*4,
            dbm=[-80,-90,-98,-77],lat=[12.]*4,lng=[77.]*4))
        train,cal,test=g.position_labels(d,np.array([[12.,77.]])*g.STRIDE)
        self.assertTrue(np.isnan(train[0]) and np.isnan(cal[0]))
        self.assertEqual(test[0],-94)

    def test_hidden_labels_cannot_drive_estimates(self):
        km=np.arange(0,101,.25)
        z=np.c_[km,np.zeros((len(km),4))]
        train=-95+np.sin(km)*20
        test=train.copy()
        cal=np.full(len(km),np.nan)
        prior=np.full(len(km),-90.)
        def predict(y):
            _,a=g.experiment(km,z,z,y,cal,test,(prior,prior),km>=0,km*0)
            return a[(a.length==10)&(a.start==10)]
        a=predict(train)
        train[(km>=10)&(km<20)]=-31
        b=predict(train)
        self.assertEqual(len(a),40)
        np.testing.assert_equal(a.predicted.to_numpy(),b.predicted.to_numpy())
        np.testing.assert_equal(a.risk.to_numpy(),b.risk.to_numpy())

    def test_unsupported_and_empty_do_not_pass(self):
        km=np.arange(10.)
        p=km*0-90
        bad=np.zeros(len(p),bool)
        s=g.score(km,50,p,p,p,p,bad,bad,None)
        self.assertFalse(s['passed'])
        self.assertEqual(s['total'],0)
        self.assertEqual(s['candidate']['n'],0)
        s=g.score(km,1,p,p,p,p,bad,bad,None)
        self.assertEqual(s['observed'],9)
        self.assertEqual(s['tested'],0)

    def test_threshold_uses_calibration_and_keeps_weak(self):
        p=np.full(100,-88.)
        p[0]=-115
        flag,cut=g.warning(p,np.full(100,-91.),np.ones(100,bool),np.linspace(0,1,100))
        self.assertIsNotNone(cut)
        self.assertTrue(flag[0])
        self.assertLessEqual(flag.sum(),15)

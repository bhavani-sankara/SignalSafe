import sys, unittest, tempfile
from pathlib import Path
from unittest.mock import patch
sys.path.append(str(Path(__file__).resolve().parents[1]/'build/trai/deps'))
import numpy as np
import pandas as pd
import remote_radio as radio
import remote_model as model

class Radio(unittest.TestCase):
    def test_satellite_and_map_fallback(self):
        with tempfile.TemporaryDirectory() as tmp,patch.object(radio,'ROOT',Path(tmp)),patch.object(
                radio,'WORLDCOVER',{'15-78.npy'}):
            (Path(tmp)/'worldcover').mkdir()
            (Path(tmp)/'wood').mkdir()
            a=np.zeros((2250,2250),dtype='uint8')
            a[750,750:753]=[10,40,95]
            np.save(Path(tmp)/'worldcover/15-78.npy',a)
            np.save(Path(tmp)/'wood/17-79.npy',np.ones((1200,1200),dtype='uint8'))
            points=np.array([[17,79+(i+.1)/750] for i in range(4)])
            _,wood,satellite=radio.samples(points,False)
            self.assertEqual(wood.tolist(),[1,0,1,1])
            self.assertEqual(satellite.tolist(),[1,1,1,0])
    def test_free_space(self):
        h=np.zeros((2,49))
        fs,knife,blocked=radio.path_loss(h,np.array([1.,2.]),1800.)
        self.assertAlmostEqual(fs[0],97.55,places=1)
        self.assertAlmostEqual(fs[1]-fs[0],6.0206,places=3)
        self.assertEqual(blocked.tolist(),[0,0])
        self.assertEqual(knife[0],0)

    def test_ridge_and_frequency(self):
        h=np.zeros((2,49));h[1,24]=100.
        _,low,f=radio.path_loss(h,np.array([3.,3.]),1800)
        _,high,_=radio.path_loss(h,np.array([3.,3.]),3500)
        self.assertGreater(low[1],low[0])
        self.assertGreater(high[1],low[1])
        self.assertGreater(f[1],0)

    def test_operator_and_missing_terrain(self):
        towers=pd.DataFrame(dict(family=['vi','jio'],radio=['LTE','NR'],lat=[13,12],long=[77,77]))
        ll=np.array([[13.001,77.],[12,77.]])
        def missing(points,heights=True):
            return np.full(len(points),np.nan),np.ones(len(points)),np.zeros(len(points))
        with patch.object(radio,'samples',side_effect=missing):
            f=radio.features(ll,towers,'vi','5G')
        self.assertAlmostEqual(f[0,0],.1112,places=3)
        self.assertEqual(f[1,0],25)
        self.assertEqual(f[0,9],1)
        self.assertEqual(f[0,6],1)
        self.assertEqual(f[:,8].sum(),0)

    def test_distance_limits(self):
        f=np.ones((5,10))
        f[3,8]=0
        self.assertEqual(model.remote_mask(np.array([.8,1.01,24,2,26]),f).tolist(),[False,True,True,False,False])

    def test_select_only_improvements(self):
        y=np.r_[np.full(10,-115),np.full(50,-95)]
        self.assertEqual(model.choose(y,y+3,y),1)
        self.assertEqual(model.choose(y,y,y+3),0)
        self.assertTrue(model.better(model.compare(y,y+3,y)))
        self.assertFalse(model.better(model.compare(y,y+3,np.r_[[-105],y[1:]])))
        self.assertFalse(model.better(model.compare(y[:40],y[:40]+3,y[:40])))

    def test_feature_cache_alignment(self):
        ll=np.array([[16.,78.],[15.,77.],[16.,78.]])
        with tempfile.TemporaryDirectory() as tmp,patch.object(model,'ROOT',Path(tmp)),patch.object(
          model,'features',side_effect=lambda x,*args:np.tile(x[:,0,None],(1,len(radio.COLUMNS)))) as build:
            a=model.cached(ll,'vi','4G',None,'test')
            b=model.cached(ll[::-1],'vi','4G',None,'test')
            np.testing.assert_array_equal(a[:,0],ll[:,0])
            np.testing.assert_array_equal(a,b[::-1])
            self.assertEqual(build.call_count,1)

if __name__=='__main__': unittest.main()

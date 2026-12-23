import sys,tempfile,unittest
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[1]/'build/trai/deps'))
import numpy as np
import pandas as pd
from v4_risk import counts,route_screen,screen,threshold,bursts,evidence,scores

class Risk(unittest.TestCase):
    def test_boundary(self):
        m=counts(np.array([-111,-110,-90]),[True,True,False])
        self.assertEqual((m['weak'],m['falseAlarms'],m['precision']),(1,1,.5))
        self.assertIsNone(counts([],[])['recall'])

    def test_route_rejects_extra_false_alarms(self):
        p=np.array([-115,-94,-88])
        applied,r=route_screen(np.array([-115,-98,-98]),p,np.ones(3,bool),np.arange(3))
        self.assertTrue(r['veto'])
        np.testing.assert_array_equal(applied,[True,False,False])
        self.assertEqual(r['after']['falseAlarms'],0)

    def test_preserves_regression_flags(self):
        p=np.array([-112,-101])
        np.testing.assert_array_equal(screen(None,None,p,None),[True,False])

    def test_no_extrapolation(self):
        class Classifier:
            def predict_proba(self,x): return np.ones((len(x),2))
        x=np.zeros((3,5)); x[1,4]=1
        output=scores((Classifier(),np.zeros((12,2)),np.ones(12)),x,np.full(3,-102),np.array([.2,.1,1.2]))
        self.assertTrue(output[0]>0)
        self.assertEqual(output[1:].tolist(),[-1,-1])

    def test_calibration_respects_ties_and_false_alarm_limit(self):
        y=np.r_[np.full(20,-113),np.full(100,-90)]
        p=np.full(120,-95)
        self.assertIsNone(threshold(y,p,np.ones(120)))
        self.assertEqual(threshold(y,p,np.r_[np.ones(20),np.zeros(100)]),1)

    def test_timestamp_spells(self):
        def raw(seconds):
            return pd.DataFrame(dict(stamp=pd.to_datetime(seconds,unit='s'),family='vi',tech='4G',a=1,b=2,lat=13,lng=77))
        self.assertTrue(bursts(raw([0,0,2,45])).empty)
        self.assertEqual(bursts(raw([0,2,30,86400,86402,86405])).burst_days.tolist(),[2])
        self.assertTrue(bursts(raw([0,2,31])).empty)

    def test_contradictory_readings(self):
        with tempfile.TemporaryDirectory() as tmp:
            frame=pd.DataFrame(dict(source=['UDT','IDT'],dbm=[-115,-88],family='vi',tech='4G',a=1,b=2,lat=13,lng=77))
            self.assertEqual(evidence(frame,Path(tmp)),{'Mixed readings':1})

if __name__=='__main__': unittest.main()

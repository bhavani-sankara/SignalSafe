import json
from pathlib import Path
import tempfile
import unittest
import numpy as np
from route_pilot import route
from local_signal import between,band

class LocalSignal(unittest.TestCase):
    def test_exact_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)
            data=dict(distance=568000,geometry=dict(coordinates=[[78,17],[77.2,14.8],[77.5,13]]))
            (p/'route.json').write_text(json.dumps(dict(routes=[data])))
            km,*_=route(.25,p)
            self.assertEqual(len(km),2273)
            self.assertEqual(km[-1],568)
            self.assertTrue((np.diff(km)>0).all())

    def test_only_bracketed_consistent_cells(self):
        x=np.array([[-.25,0,100,2,0],[.25,0,100,2,0]])
        q=np.array([[0,0,100,5,0],[0,0,100,5,1],[0,0,160,5,0],
                    [0,0,100,40,0],[.6,0,100,2,0],[0,.6,100,2,0]])
        p=between(x,np.array([-80.,-84.]),q)
        self.assertEqual(p[0],-82.)
        self.assertTrue(np.isnan(p[1:]).all())
        for y in ([-109,-112],[-82,-94],[-122,-92]):
            self.assertTrue(np.isnan(between(x,np.array(y),q)).all())
        self.assertTrue(np.isnan(between(x[:1],np.array([-80]),q)).all())
        np.testing.assert_equal(band(np.array([-111,-110,-95])),[0,1,2])

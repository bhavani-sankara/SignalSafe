import json,sqlite3,sys,tempfile,time,unittest
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[1]/'build/trai/deps'))
import numpy as np
from forecast_release import merge
from v4_data import split
from v4_model import approved,gap_pass,metrics,separated,calibrate,score_bands,hide_roads
from field_checks import cell

class Validation(unittest.TestCase):
    def test_roles_and_buffer(self):
        a=np.arange(80)
        self.assertTrue((split(a,a)==split(a//8*8,a//8*8)).all())
        x=np.array([[0,0],[0,.24],[.3,0]])
        np.testing.assert_array_equal(separated(x,[False,True,True],[True,False,False]),[2])

    def test_uncalibrated_distance(self):
        b=calibrate(np.ones(30),np.zeros(30),np.ones(30))
        low,high=score_bands(b,[1,10])
        self.assertEqual(low,1)
        self.assertTrue(np.isnan(high))

    def test_paired_gate(self):
        y=np.r_[np.full(10,-115.),np.full(30,-90.)]
        old=metrics(y,y+3)
        score=metrics(y,y+1)
        national=dict(temporal=dict(n=35,mae=7),coverage=.9)
        self.assertTrue(approved(old,score,6,national))
        self.assertFalse(approved(old,score,4,national))
        self.assertFalse(approved(old,dict(score,falseSafe=1),6,national))
        self.assertFalse(approved(old,old,6,national))
        self.assertFalse(gap_pass(score,6,dict(n=0)))
        self.assertTrue(gap_pass(score,6,score))

    def test_hidden_lengths(self):
        road=np.zeros((241,5))
        km=np.arange(241)*.25
        road[:,0]=km
        x=road.copy()
        x[:,1]=20
        trials=hide_roads(x,np.full(len(x),-99.),np.arange(len(x)),road,km,np.arange(241))
        self.assertEqual(set(trials),{'1','5','10','25','50'})
        self.assertGreaterEqual(len(trials['1']['positions']),10)

class Feed(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name)
        self.db=sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript('CREATE TABLE observations(route,layer,km,dbm,pred,held,day);CREATE TABLE gaps(a,b,op);')
        self.grid=self.root/'frozen'/'predictions.csv'
        self.grid.parent.mkdir()
        self.grid.write_text('km,family,tech,lat,lng,estimated_dbm\n0,airtel,4G,17.3,78.4,-95\n')
        (self.root/'candidate').mkdir()
        (self.root/'candidate/r.csv').write_text('km,family,tech,dbm,error90,eligible\n0,airtel,4G,-88,10,True\n')
        self.manifest(True)

    def manifest(self,passed):
        record=dict(version='frozen',layers={'airtel 4G':dict(passed=passed,approved=1)})
        (self.root/'current.json').write_text(json.dumps(dict(at=time.time(),routes=dict(r=record),folder='candidate')))

    def output(self):
        return merge(self.db,{'r':self.grid},[],self.root)[0]

    def test_approve_withdraw(self):
        self.assertEqual(self.output(),[[1730000,7840000,'airtel','4G',-880]])
        self.manifest(False)
        self.assertEqual(self.output(),[])

    def test_handset_veto(self):
        self.db.execute("INSERT INTO observations VALUES('r','airtel 4G',0,-122,-95,1,'2026-12-12')")
        self.assertEqual(self.output(),[])

    def test_service_gap_veto(self):
        self.db.execute("INSERT INTO gaps VALUES(?,?,'airtel')",cell(17.3,78.4))
        self.assertEqual(self.output(),[])

    def test_version_check(self):
        self.assertEqual(merge(self.db,{'r':self.root/'different/grid'},[],self.root)[0],[])

if __name__=='__main__': unittest.main()

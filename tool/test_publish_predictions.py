"""Isolated release checks. The test feed never connects to production."""
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

import field_scale
import publish_predictions as pub


class Publishing(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root=Path(tmp.name)
        path=root/"run1"/"predictions.csv"
        path.parent.mkdir()
        path.write_text("km,lat,lng,family,tech,estimated_dbm\n"
            "0,17.310001,78.4,airtel,4G,-90\n"
            "1,17.32,78.41,airtel,4G,\n"
            "2,17.33,78.45,airtel,4G,-95\n"
            "0,17.31,78.4,jio,5G,-93\n")
        self.routes={"route":path}
        self.db=field_scale.initialize(root)
        self.addCleanup(self.db.close)
        self.db.execute("INSERT INTO routes VALUES('route','run1')")
        self.key=("route","airtel 4G",0)
        for i in range(4):
            self.fix(i,False,-100)
        field_scale.fit(self.db,self.key,True)

    def fix(self,i,held,obs,pred=-90):
        self.db.execute("INSERT INTO observations VALUES(?,?,?,?,?,?,?,?,?)",
            (*self.key,i*.25,"2026-01-0"+str(1+int(held)*2+i%2),
             ("test" if held else "train")+str(i%2),int(held),pred,obs))

    def test_decisions(self):
        for i in range(4):
            self.fix(i,True,-100)
        self.assertEqual(pub.build(self.db,self.routes)[0],[])
        self.fix(4,True,-100)
        self.assertEqual(pub.build(self.db,self.routes)[0],[[1731000,7840000,"airtel","4G",-944]])
        self.db.execute("UPDATE observations SET dbm=-90 WHERE held")
        self.assertEqual(pub.build(self.db,self.routes)[1]["route"]["no_gain"],1)
        self.db.execute("UPDATE observations SET dbm=-85 WHERE held")
        self.db.execute("UPDATE models SET bias=5")
        self.db.execute("UPDATE observations SET dbm=-113,pred=-112 WHERE held AND km=0")
        self.assertEqual(pub.build(self.db,self.routes)[1]["route"]["weak_risk"],1)

    def test_promotion_recheck_and_withdrawal(self):
        for i in range(5):
            self.fix(i,True,-100)
        live=dict(points=[],made=time.time(),version=pub.version([]))
        with patch.object(pub,"status",{}),patch.object(pub,"last_check",0),patch.object(
            pub,"read_live",side_effect=lambda:dict(live)),patch.object(pub,"post",side_effect=live.update) as post:
            pub.publish(self.db,self.routes,True)
            self.assertEqual(pub.status["live"],1)
            pub.publish(self.db,self.routes,True)
            self.assertEqual(post.call_count,1)
            self.db.execute("DELETE FROM observations WHERE held")
            pub.publish(self.db,self.routes,True)
            self.assertEqual(live["points"],[])
            self.assertEqual(pub.status["live"],0)

    def test_no_false_confirmation(self):
        for i in range(5):
            self.fix(i,True,-100)
        with patch.object(pub,"status",{}),patch.object(pub,"last_check",0),patch.object(
            pub,"read_live",return_value=dict(version="old",made=0)),patch.object(pub,"post"):
            pub.publish(self.db,self.routes,True)
            self.assertIsNone(pub.status["live"])


if __name__=="__main__":
    unittest.main()

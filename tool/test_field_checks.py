import tempfile
import unittest
from pathlib import Path
import field_checks as fc

SID="1c55020f-bf4b-4154-9903-dce51811e711"


def trip(days=1,state="out",network="",dbm="",data="unknown",accuracy=8,mock=0):
    rows=[",".join(fc.HEADER)]
    for day in range(days):
        for i in range(3):
            t=1767225600000+day*86400000+i*5000
            rows.append(f"{SID},{t},17.384885,78.486691,{accuracy},40410,{network},{state},{data},{dbm},,2000,{mock}")
    return ("\n".join(rows)+"\n").encode()


class Checks(unittest.TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root=Path(d.name)
        self.weak=self.root/"weak.csv"
        a,b=fc.cell(17.384885,78.486691)
        self.weak.write_text(f"a,b,family\n{a},{b},airtel\n")

    def test_repetition(self):
        one=fc.parse(trip())[1]
        two=fc.parse(trip(2))[1]
        self.assertEqual(fc.gaps(two,self.weak)[0][3],"single")
        two[3:]=[("other",*r[1:]) for r in two[3:]]
        self.assertEqual(fc.gaps(one*3,self.weak)[0][3],"single")
        self.assertEqual(fc.gaps(two,self.weak)[0][3:5],["repeat",2])
        self.assertEqual(fc.gaps(two,self.weak)[0][-1],1)
        service=fc.parse(trip(state="service",network="40410"))[1]
        self.assertEqual(fc.gaps(two+service,self.weak)[0][3],"mixed")
        self.assertFalse(fc.gaps(two[:2]+two[3:5],self.weak))
        self.assertFalse(fc.gaps(fc.parse(trip(2,data="validated"))[1],self.weak))
        self.assertFalse(fc.gaps(fc.parse(trip(2,state="disabled"))[1],self.weak))

    def test_filter(self):
        for raw in (trip(mock=1),trip(accuracy=65),trip(network="405854"),trip(dbm="-100"),
                    trip(state="service",network="40410",dbm="-80").replace(b"2000,0",b"20000,0"),b"bad"):
            with self.assertRaises(ValueError):
                fc.accept(raw,self.root)

    def test_match(self):
        raw=trip(2,"service","40410","-117")
        self.assertFalse(fc.accept(raw,self.root)["duplicate"])
        self.assertTrue(fc.accept(raw,self.root)["duplicate"])
        with self.assertRaises(ValueError):
            fc.accept(trip(),self.root)
        model=self.root/"predictions.csv"
        model.write_text("km,lat,lng,family,tech,estimated_dbm\n0,17.384885,78.486691,airtel,4G,-87\n"
                         "0,17.384885,78.486691,jio,4G,-77\n0,17.384885,78.486691,airtel,5G,-77\n")
        files=list((self.root/"inbox").glob("*.csv"))
        report=fc.scan(self.root,files*2,{"test":model},self.weak)
        self.assertEqual(report["sessions"],1)
        self.assertEqual(report["routes"]["test"]["layers"],{"airtel 4G":dict(n=2,mae=30,optimistic=2,pessimistic=0)})
        model.write_text(model.read_text().replace("17.384885","18.384885"))
        self.assertFalse(fc.evaluate(fc.parse(raw)[1],model)["layers"])


if __name__=="__main__":
    unittest.main()

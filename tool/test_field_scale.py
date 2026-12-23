"""Isolated tests for ingestion, per-section calibration and H3 rollups."""
import datetime
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

import field_checks as fc
import field_scale as fs
import coverage_index as ci
from test_field_checks import trip,SID


def session(day,held=False,dbm=-100,lon="78.486691"):
    for i in range(1000):
        sid=str(uuid.uuid5(uuid.NAMESPACE_DNS,f"{day}/{lon}/{dbm}/{i}"))
        if fs.held_out(sid)==held:
            break
    lines=trip(state="service",network="40410",dbm=str(dbm)).decode().splitlines()
    for i in range(1,len(lines)):
        fields=lines[i].split(",")
        fields[0]=sid
        fields[1]=str(int(fields[1])+86400000*day)
        fields[3]=lon
        lines[i]=",".join(fields)
    return ("\n".join(lines)+"\n").encode()


class Scale(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root=Path(temp.name)
        self.db=fs.initialize(self.root)
        self.addCleanup(self.db.close)
        self.models={"a":self.model("run1",-90)}
        self.weak=self.root/"weak.csv"

    def model(self,name,value):
        p=self.root/name/"predictions.csv"
        p.parent.mkdir()
        p.write_text(f"km,lat,lng,family,tech,estimated_dbm\n0,17.384885,78.486691,airtel,4G,{value}\n"
                     f"3,17.384885,78.521,airtel,4G,{value}\n")
        return p

    def scan(self):
        return fs.update(self.db,self.root,fc.trip_files(self.root),self.models,self.weak)

    def test_compression_duplicate_replay_and_withdrawal(self):
        raw=session(0)
        with patch.object(fc,"ROOT",self.root):
            fc.accept(raw)
            self.assertTrue(fc.accept(raw)["duplicate"])
        self.assertEqual(fs.replays(self.root),1)
        p=next(fc.trip_files(self.root))
        self.assertEqual(p.suffix,".gz")
        self.assertEqual(fc.read_trip(p),raw)
        self.assertLess(p.stat().st_size,len(raw))
        first=self.scan()
        self.assertEqual((first["usable"],first["field_cells"]),(3,1))
        with patch.object(fc,"read_trip",side_effect=AssertionError("reread")):
            self.assertEqual(self.scan()["processed"],0)
        copy=raw.replace(raw.splitlines()[1][:36],SID.encode())
        fc.accept(copy,self.root)
        second=self.scan()
        self.assertEqual((second["sessions"],second["duplicates"]),(1,3))
        self.assertEqual(self.db.execute("SELECT sum(readings) FROM h3_stats").fetchone()[0],12)
        export=ci.pq.ParquetFile(self.root/"field_h3.parquet")
        self.assertEqual(export.metadata.row_group(0).column(0).compression,"ZSTD")
        export.close()
        p.unlink()
        self.assertEqual(self.scan()["usable"],3)
        next(fc.trip_files(self.root)).unlink()
        self.assertEqual(self.scan()["sessions"],0)
        self.assertFalse((self.root/"field_h3.parquet").exists())

    def test_incremental_and_holdout(self):
        for day in range(3):
            fc.accept(session(day),self.root)
            result=self.scan()
            self.assertEqual(result["trained"],int(day==2))
        before=self.db.execute("SELECT bias,trained FROM models").fetchone()
        self.assertAlmostEqual(before[0],-3.75)
        fc.accept(session(4,True,-110),self.root)
        metrics=self.scan()["routes"]["a"]["layers"]["airtel 4G"]
        self.assertEqual((metrics["mae"],metrics["candidate"],metrics["n"]),(20,16.25,1))
        self.assertEqual(self.db.execute("SELECT bias,trained FROM models").fetchone(),before)
        fc.accept(session(5,lon="78.521"),self.root)
        self.assertEqual(self.scan()["changed"],1)
        self.assertEqual(self.db.execute("SELECT bias,trained FROM models WHERE section=0").fetchone(),before)
        self.models["b"]=self.model("run2",-100)
        self.assertEqual(self.scan()["routes"]["b"]["trained"],1)
        self.models["a"]=self.model("run3",-95)
        self.assertEqual(self.scan()["routes"]["a"]["layers"]["airtel 4G"]["mae"],15)
        self.assertEqual(self.db.execute("SELECT count(*) FROM seen").fetchone()[0],15)

    def test_gaps_and_community_removal(self):
        raw=trip()
        fc.accept(raw,self.root)
        lines=trip(2).decode().splitlines()
        raw=("\n".join(lines[:1]+lines[-3:])+"\n").replace(SID,str(uuid.uuid4())).encode()
        grant=self.root/"community"/str(uuid.uuid4())
        fc.accept(raw,grant)
        self.assertEqual(self.scan()["repeats"],1)
        next((grant/"inbox").glob("*.csv*")).unlink()
        result=self.scan()
        self.assertEqual((result["repeats"],result["events"]),(0,1))

    def test_national_checkpoint(self):
        table=ci.pa.table(dict(lat=[17.0]*2,lng=[78.0]*2,stamp=[datetime.datetime(2026,1,1)]*2,
                          family=["jio"]*2,tech=["5G"]*2,dbm=[-117.]*2))
        for name in ("a","a","b"):
            path=self.root/(name+".parquet")
            ci.pq.write_table(table,path)
            ci.ingest(self.db,path)
        s=ci.summary(self.db,2,"Watching")
        self.assertEqual((s["done"],s["unique"],s["duplicates"]),(2,1,3))
        self.assertEqual(s["cells"],{7:1,8:1,9:1,10:1})


if __name__=="__main__":
    unittest.main()

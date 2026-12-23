import sys,unittest
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[1]/'build/trai/deps'))
import numpy as np
import pandas as pd
from tower_watch import valid,COLUMNS
from tower_features import context,leads

class Towers(unittest.TestCase):
    def setUp(self):
        self.legacy=pd.DataFrame([['vi','LTE',13.,77.],['jio','NR',13.,77.]],columns=['family','radio','lat','long'])
        self.new=pd.DataFrame([['unknown','mobile',13.,77.,'OSM','2026-01-01'],
                              ['jio','NR',13.,77.,'Licensed import','2026-01-01']],columns=COLUMNS)
    def test_generic_site_is_not_5g(self):
        f=context(np.array([[13.,77.]]),'vi','5G',self.legacy,self.new)[0]
        self.assertEqual(f[0],0)
        self.assertEqual(f[2],50)
        self.assertEqual(f[4],50)
        self.assertEqual(f[5],50)
        self.assertEqual(f[6],0)

    def test_nr_match(self):
        f=context(np.array([[13.,77.]]),'jio','5G',self.legacy,self.new)[0]
        self.assertEqual(f[4],0)
        self.assertEqual(f[5],0)
        self.assertEqual(f[6],1)
        self.assertEqual(f[7],1)

    def test_reject_invalid_and_duplicate(self):
        clean=valid(pd.concat([self.new,self.new,self.new.assign(lat=0),self.new.assign(radio='wifi')]))
        self.assertEqual(len(clean),1)

    def test_leads_require_operator_dates_and_proximity(self):
        d=pd.DataFrame(dict(day=['2025-01-01','2025-01-02'],family='vi',tech='5G',source='IDT',lat=13.,lng=77.,dbm=-83))
        self.assertEqual(len(leads(d,self.legacy)),1)
        for invalid in [d.assign(day='2025-01-01'),d.assign(lat=14.),d.assign(family='jio'),d.assign(dbm=-95)]:
            self.assertTrue(leads(invalid,self.legacy).empty)

if __name__=='__main__':unittest.main()

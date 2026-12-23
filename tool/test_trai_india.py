import sqlite3
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import trai_india as t


class IndiaTest(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        t.initialize(self.db)

    def test_resume_preserves_completed_and_queued(self):
        job = self.db.execute('select id,layer,z,x,y from jobs where z=4 limit 1').fetchone()
        with patch.object(t, 'decode', return_value=[(17.4, 78.4, {})]):
            t.complete(self.db, job, b'test')
        t.initialize(self.db)
        self.assertEqual(self.db.execute("select count(*) from jobs where state='done'").fetchone()[0], 1)
        self.assertEqual(self.db.execute("select count(*) from jobs where z=11").fetchone()[0], 1)
        self.assertEqual(self.db.execute("select count(distinct layer) from jobs").fetchone()[0], 8)

    def test_all_children_and_empty(self):
        self.assertEqual(list(t.children('a', 8, 1, 1, [])), [])
        kids = list(t.children('a', 8, 1, 1, [(17, 78, {})]))
        self.assertEqual({r[2:4] for r in kids}, {(2, 2), (2, 3), (3, 2), (3, 3)})

    def test_mixed_radio_and_duplicates(self):
        p = (17.4, 78.4, {'Technology':'NR_NSA,LTE', 'rsrp':'-92', 'ssRsrp':'-97'})
        rows = list(t.records('1-coverage-2026', 15, 1, 1, [p,p]))
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]['rsrp'], rows[0]['ssRsrp']), ('-92','-97'))
        self.assertEqual(rows[0]['family'], 'airtel')

    def test_state_first_including_new_children_and_restart(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'state.geojson'
            path.write_text('{"type":"Polygon","coordinates":[[[78,17],[79,17],[79,18],[78,18],[78,17]]]}')
            x,y = t.xyz(17.4,78.4,10)
            t.enqueue(self.db, [('outside',10,700,400,1),('inside',10,x,y,1)])
            self.db.commit()
            t.prioritize_state(self.db,path)
            parent = t.state_job(self.db)
            self.assertEqual(parent[1], 'inside')
            with patch.object(t, 'decode', return_value=[(17.4,78.4,{})]):
                t.complete(self.db,parent,b'test')
            self.assertEqual(t.state_job(self.db)[2],11)
            # Reopen a copy of the durable queue without any temporary tables.
            with sqlite3.connect(':memory:') as copy:
                self.db.backup(copy)
                t.prioritize_state(copy,path)
                self.assertEqual(t.state_job(copy),t.state_job(self.db))
                while job := t.state_job(copy):
                    self.assertEqual(job[1],'inside')
                    copy.execute("update jobs set state='empty' where id=?",(job[0],))
                self.assertIsNotNone(t.next_job(copy,0))
                self.assertEqual(copy.execute("select state from jobs where layer='outside'").fetchone()[0],'todo')

    def test_throttle(self):
        self.assertEqual(t.backoff(0, '600'), 600)
        self.assertGreater(t.backoff(2, None), t.backoff(1, None))

    def test_national_sweep_ignores_legacy_priority(self):
        with tempfile.TemporaryDirectory() as folder:
            land = Path(folder).resolve()/'land.sqlite'
            db = sqlite3.connect(land)
            db.execute("create table jobs as select 1 id,'airtel' op,'4G' tech,740 x,455 y")
            db.close()
            t.seed_land(self.db,land)
            first=t.next_job(self.db,0)
            self.assertEqual(first[2:],(10,740,455))
            self.db.execute("update jobs set state='empty' where id=?",(first[0],))
            t.seed_land(self.db,land)
            self.assertNotEqual(t.next_job(self.db,5)[0],first[0])
            t.enqueue(self.db,[('legacy',15,1,1,-3)])
            self.assertNotEqual(t.next_job(self.db,1)[1],'legacy')
            self.assertEqual(self.db.execute('select count(*) from jobs where z=10').fetchone()[0],len(t.LAYERS))


if __name__ == '__main__':
    unittest.main()

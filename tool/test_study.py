from contextlib import closing
import sqlite3
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import study


class StudyTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        base = patch.object(study, 'BASE', self.path)
        base.start()
        self.addCleanup(base.stop)
        study.register('north', 'North', [(1,2),(1,2)], ['1-coverage-2026'])
        study.register('south', 'South', [(1,2),(3,4)], ['1-coverage-2026'])

    def test_focus(self):
        catalog, active = study.catalog()
        self.assertEqual(active,'south')
        self.assertEqual(len(catalog['north']['tiles']),1)
        study.activate('north')
        self.assertEqual(study.catalog()[1],'north')
        with self.assertRaises(ValueError):
            study.register('north','Other',[(5,6)],['1-coverage-2026'])

    def test_overlap(self):
        import collection_progress as progress

        catalog, active = study.catalog()
        self.assertEqual(active, 'south')
        self.assertEqual(catalog['north']['tiles'], [[1, 2]])
        self.assertEqual(catalog['south']['tiles'], [[1, 2], [3, 4]])
        self.assertEqual(catalog['south']['layers'], ['1-coverage-2026'])

        # The dashboard now reports national progress regardless of the
        # active study. Count shared jobs once, and distinct layers separately.
        with closing(sqlite3.connect(self.path/'queue.sqlite')) as db:
            db.executescript("""
                create table jobs(layer,z,x,y,state,points);
                create table cooldown(until_ts);
                insert into jobs values ('1-coverage-2026',15,1,2,'done',72),
                   ('1-coverage-2026',15,3,4,'empty',0),
                   ('1-coverage-2026',15,5,6,'todo',0),
                   ('2-coverage-2026',15,1,2,'done',80);
            """)
        land = self.path/'land.sqlite'
        with closing(sqlite3.connect(land)) as db:
            db.executescript("""
                create table jobs(op,tech,x,y,state);
                create table cooldown(op,until_ts);
            """)
        (self.path/'v4').mkdir()
        with closing(sqlite3.connect(self.path/'v4/udt.sqlite')) as db:
            db.executescript("create table jobs(done); create table cells(id);")

        with patch.multiple(progress, BASE=self.path, TRAI=self.path,
                            LAND=land, DEM=self.path, LOG=self.path/'log.json'):
            for key in ('north', 'south'):
                study.activate(key)
                sample = progress.sample(record=False)
                self.assertEqual(sample['counts']['todo'], 1)
                self.assertEqual(sample['counts']['empty'], 1)
                report = progress.report(set(), snapshot=sample)
                self.assertEqual(report['points'], 152)
                self.assertEqual(report['sources'][0]['done'], 3)
                self.assertEqual(report['sources'][0]['total'], 4)
                self.assertIn('1 queued', report['sources'][0]['detail'])


if __name__ == '__main__':
    unittest.main()

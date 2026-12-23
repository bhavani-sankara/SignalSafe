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
        import sys
        with patch.dict(sys.modules,{'psutil':unittest.mock.MagicMock()}):
            import live_dashboard as monitor
        with sqlite3.connect(self.path/'queue.sqlite') as db:
            db.executescript("""
                create table jobs(layer,z,x,y,state,points);
                create table cooldown(until_ts);
                insert into jobs values ('1-coverage-2026',15,1,2,'done',72),
                   ('1-coverage-2026',15,3,4,'empty',0),
                   ('1-coverage-2026',15,5,6,'todo',0),
                   ('2-coverage-2026',15,1,2,'done',80);
            """)
        db.close()
        with patch.object(monitor,'TRAI',self.path):
            q = monitor.queue(*study.catalog())
            with patch.object(monitor,'workers',return_value=set()), patch.object(
                    monitor,'read_index',return_value='example.pbf'), patch.object(
                    monitor,'tiles',return_value=[]), patch.object(monitor,'DEM',self.path):
                (self.path/'catalog-30.txt').touch()
                self.assertIsNone(monitor.snapshot()['model'])
                self.assertEqual(monitor.snapshot('north')['selected'],'north')
                self.assertEqual(monitor.snapshot('india')['trai']['scope']['points'],152)
        self.assertEqual(q['areas']['north']['checked'],1)
        self.assertEqual(q['scope']['checked'],2)
        self.assertEqual(q['scope']['points'],72)
        self.assertEqual(q['points'],152)
        self.assertEqual(q['pending'],1)


if __name__ == '__main__':
    unittest.main()

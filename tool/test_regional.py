import unittest
from unittest.mock import patch
from pathlib import Path
import tempfile
import json

import regional
import study
from india_elevation import tiles


class RegionalTest(unittest.TestCase):
    def test_outside_pilot(self):
        plan = regional.plan([28.61,28.99],[77.21,77.01])
        self.assertIn((29,76),plan['elevation'])
        self.assertIn((28,77),plan['elevation'])
        self.assertGreater(plan['bounds'][1],28)
        self.assertLess(plan['longitude_km'],100)
        self.assertEqual(regional.radio_codes()[404068],'bsnl')
        self.assertEqual(regional.radio_codes()[404049],'airtel')

    def test_study_does_not_change_dem_order_and_protects_geometry(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(study,'BASE',Path(temp)):
            out = study.folder('delhi')
            study.write(out/'route.json',{'geometry':'first'})
            regional.configure('delhi',[28.61],[77.21])
            study.register('delhi','Delhi',[(1,2)],['1-coverage-2025'])
            names=['Copernicus_DSM_COG_10_N17_00_E078_00_DEM','Copernicus_DSM_COG_10_N09_00_E076_00_DEM']
            self.assertEqual(tiles('\n'.join(names))[0][0],(9,76))
            study.write(out/'route.json',{'geometry':'different'})
            with self.assertRaises(ValueError):
                regional.configure('delhi',[28.7],[77.3])

    def test_launch_reuses_running_collectors(self):
        import sys
        from unittest.mock import MagicMock
        dashboard = MagicMock()
        dashboard.workers.return_value = {'trai_india','india_elevation','live_dashboard'}
        with patch.dict(sys.modules,{'live_dashboard':dashboard}), patch.object(regional,'start') as start:
            regional.launch('test-route')
            self.assertEqual(start.call_count,1)
            self.assertEqual(start.call_args.args[0],'watch_route_pilot')
            self.assertEqual(start.call_args.args[-1],'test-route')


if __name__ == '__main__':
    unittest.main()

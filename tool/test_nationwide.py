import unittest
from unittest.mock import patch
import numpy as np
from india_roads import candidates, index_batch
from national_monitor import summarize

class NationalTests(unittest.TestCase):
    def test_hex_metadata_stays_inside_the_source_cell(self):
        import h3
        import struct
        from app_evidence import footprint
        for lat,lon in [(17.385,78.4867),(28.6,77.2),(9.9,76.2),(26.1,91.7)]:
            key=h3.latlng_to_cell(lat,lon,10)
            centre=h3.cell_to_latlng(key)
            raw=footprint(*centre)
            self.assertEqual((raw[8],raw[17]),(254,255))
            offsets=struct.unpack('>6b3x6b3x',raw)
            for i,point in enumerate(h3.cell_to_boundary(key)):
                for j in range(2):
                    self.assertEqual(round(centre[j]*1e5)+offsets[2*i+j],round(point[j]*1e5))
            self.assertEqual(footprint(centre[0]+.0001,centre[1]),b'')

    def test_real_edges_only_and_missing_terrain(self):
        import shapely as sh
        bitmap=np.zeros((888,212),dtype='uint8')
        line=sh.LineString([(67.1,5.2),(67.2,5.2)])
        samples={}
        index_batch([(123,'local',line.wkb)],bitmap,samples)
        self.assertEqual(len(samples),1)
        with patch('v4_data.terrain',side_effect=lambda pts:pts):
            lat,lon,_=candidates(np.array([[5.2,67.15]]),bitmap)
            self.assertGreater(len(lat),4)
            self.assertLess(abs(lon-67.15).max(),.01)
            self.assertEqual(len(candidates(np.array([[5.9,67.15]]),bitmap)[0]),0)

    def test_map_only_and_unknown_are_not_strength(self):
        sample=[dict(kind=kind,**dict.fromkeys(['all','airtel','bsnl','jio','vi'],v))
                for kind,v in [('highway',[0,0,200,100]),('local',[10,20,0,0])]]
        result=summarize(sample)
        self.assertEqual(result['all']['jio'],dict(metres=[10,20,200,100],blank=1))
        self.assertEqual(result['local']['count'],1)

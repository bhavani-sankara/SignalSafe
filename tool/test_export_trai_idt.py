import unittest

from export_trai_idt import cells, coordinates, geohash


class TraiTest(unittest.TestCase):
    def test_postgis_reference(self):
        self.assertEqual(geohash(57.64911, 10.40744), 'u4pruy')

    def test_hyderabad_xyz(self):
        lat, lon = coordinates(12, 2941, 1847, 17, 370, 4096)
        self.assertAlmostEqual(lat, 17.385, places=4)
        self.assertAlmostEqual(lon, 78.4867, places=4)

    def test_sample_only_cells(self):
        rows = [dict(cell='tepu3g', family='airtel', dbm=v)
                for v in ('-120', '-85', '', '0')]
        rows.append(dict(cell='tepu3g', family='jio', dbm='-95'))
        a, j = cells(rows)
        self.assertEqual(a['samples_n'], 2)
        self.assertEqual(a['confidence'], .5)
        self.assertEqual(a['score'], .5)
        self.assertAlmostEqual(j['score'], 25 / 35)


if __name__ == '__main__':
    unittest.main()

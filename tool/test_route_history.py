import struct
import unittest

import route_history as history


class RouteHistory(unittest.TestCase):
    def test_duplicate_networks_and_repeated_road(self):
        start=(78.481,17.33)
        end=(78.481,17.43)
        grid=int(17.381*444)*16000+int(78.481*424)-28000
        raw=b'IDT1'+b''.join(struct.pack('<IhIHHH',grid*8+i,dbm,7,20050,20051,2)
                              for i,dbm in [(0,-1180),(1,-1030),(4,-1100)])
        layers=history.read_cells(raw)
        result=history.summarize([start,end,start],22.2,layers)
        self.assertAlmostEqual(result['measured'],.5,places=3)
        self.assertAlmostEqual(result['unknown'],21.7,places=3)
        self.assertEqual(result['rows']['Airtel 4G']['samples'],7)
        self.assertEqual(result['rows']['Airtel 4G']['weak'],.5)
        self.assertEqual(result['rows']['Jio 4G']['weak'],0)
        self.assertEqual(result['rows']['Airtel 5G']['last'],'2024-11-24')

    def test_unknown_remains_unknown(self):
        result=history.summarize([(77,15),(77.01,15)],1.2,{'Vi 4G':{}})
        self.assertEqual(result['unknown'],1.2)
        self.assertEqual(result['rows']['Vi 4G']['weak'],0)
        self.assertIsNone(result['rows']['Vi 4G']['last'])

    def test_empty_and_corrupt(self):
        self.assertEqual(history.summarize([(77,15),(77,15)],0,{}),{})
        with self.assertRaises(ValueError):
            history.read_cells(b'BAD!')


if __name__=='__main__':
    unittest.main()

"""Tests for import_opencellid.py. No file or network needed:

    python3 tool/test_import_opencellid.py
"""

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from import_opencellid import boxes, inside, norm_header, tower  # noqa: E402


def rec(**kw):
    base = {"radio": "LTE", "mcc": "405", "mnc": "857", "lac": "1201", "cid": "998877",
            "long": "78.8681", "lat": "16.0726", "range": "3500", "sample": "12"}
    base.update(kw)
    return base


class Towers(unittest.TestCase):
    def test_a_good_row(self):
        t = tower(rec())
        self.assertEqual(t["operator"], "405-857")
        self.assertEqual(t["location"], "SRID=4326;POINT(78.868100 16.072600)")
        self.assertEqual((t["range_m"], t["samples"], t["area"], t["cell"]), (3500, 12, 1201, 998877))

    def test_two_digit_networks_keep_their_zero(self):
        self.assertEqual(tower(rec(mcc="404", mnc="2"))["operator"], "404-02")
        self.assertEqual(tower(rec(mcc="234", mnc="15"))["operator"], "234-15")

    def test_bad_rows_are_skipped(self):
        self.assertIsNone(tower(rec(radio="WIFI")))
        self.assertIsNone(tower(rec(lat="abc")))
        self.assertIsNone(tower(rec(lat="0", long="0")))
        self.assertIsNone(tower(rec(lat="95")))

    def test_range_is_clamped_and_defaulted(self):
        self.assertEqual(tower(rec(range="0"))["range_m"], 2000)
        self.assertEqual(tower(rec(range="10"))["range_m"], 50)
        self.assertEqual(tower(rec(range="999999"))["range_m"], 100000)

    def test_both_header_styles(self):
        self.assertEqual([norm_header(h) for h in ["radio", "net", "area", "cell", "lon", "samples"]],
                         ["radio", "mnc", "lac", "cid", "long", "sample"])
        self.assertEqual(norm_header(" LAT "), "lat")

    def test_bbox_and_rebuild_boxes(self):
        t = tower(rec())
        self.assertTrue(inside(t, (78, 16, 79, 17)))
        self.assertFalse(inside(t, (70, 10, 71, 11)))
        parts = list(boxes((77, 15, 81, 19)))
        self.assertEqual(len(parts), 4)
        self.assertTrue(all((e - w) <= 2 and (n - s) <= 2 for w, s, e, n in parts))


if __name__ == "__main__":
    unittest.main()

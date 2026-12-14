"""Tests for import_osm_pois.py's tag rules. No OSM file or network needed:

    python3 tool/test_import_osm_pois.py
"""

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from import_osm_pois import classify, inside, row, subtitle, selected_rules  # noqa: E402


class Rules(unittest.TestCase):
    def test_help_points_keep_even_without_a_name(self):
        self.assertEqual(classify({"amenity": "fuel"}), ("fuel", 2, "Fuel station"))
        self.assertEqual(classify({"amenity": "hospital", "name": "NIMS"}), ("hospital", 3, "NIMS"))

    def test_landmarks_need_a_name(self):
        self.assertIsNone(classify({"amenity": "place_of_worship"}))
        self.assertIsNone(classify({"highway": "bus_stop"}))
        self.assertEqual(
            classify({"amenity": "place_of_worship", "name": "Sri Bhramaramba temple"}),
            ("place_of_worship", 2, "Sri Bhramaramba temple"),
        )

    def test_english_name_and_wikidata(self):
        self.assertEqual(
            classify({"place": "village", "name": "దోర్నాల", "name:en": "Dornala", "wikidata": "Q1"}),
            ("village", 3, "Dornala"),
        )

    def test_ignored_things(self):
        self.assertIsNone(classify({"building": "yes", "name": "Some house"}))
        self.assertIsNone(classify({}))

    def test_subtitle(self):
        self.assertEqual(
            subtitle({"emergency": "yes", "addr:city": "Achampet", "addr:district": "Nagarkurnool"}),
            "Achampet · Nagarkurnool",
        )
        self.assertEqual(subtitle({}), "")

        self.assertEqual(subtitle({"opening_hours": "24/7"}), "24h")

    def test_essentials(self):
        rules = selected_rules(True)
        for tags in [{"amenity": "clinic"}, {"place": "village"}, {"amenity": "school"},
                     {"highway": "bus_stop"}, {"amenity": "fuel", "access": "private"}]:
            self.assertIsNone(classify(dict(tags, name="Example"), rules))
        for key, value, kind in [
            ("healthcare", "hospital", "hospital"), ("amenity", "police", "police"),
            ("shop", "car_repair", "mechanic"), ("amenity", "fuel", "fuel"),
            ("amenity", "pharmacy", "pharmacy"), ("railway", "station", "railway_station"),
            ("amenity", "bus_station", "bus_stop"), ("place", "town", "town"),
            ("place", "city", "city")
        ]:
            self.assertEqual(classify({key: value, "name": "Example"}, rules)[0], kind)

    def test_row_and_bbox(self):
        r = row("node", 42, 16.0733, 78.8687, {"amenity": "police", "phone": "100"})
        self.assertEqual(r["id"], "osm:node/42")
        self.assertEqual(r["location"], "SRID=4326;POINT(78.868700 16.073300)")
        self.assertEqual(r["details"], {"phone": "100"})
        self.assertTrue(inside((15.5, 77.5, 18.0, 79.5), 16.07, 78.87))
        self.assertFalse(inside((15.5, 77.5, 18.0, 79.5), 51.5, -0.12))
        self.assertTrue(inside(None, 51.5, -0.12))


if __name__ == "__main__":
    unittest.main()

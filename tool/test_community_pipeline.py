"""Synthetic encrypted trips, isolated from the live queue and the real inbox."""
import hashlib
import json
import os
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

import field_checks as checks
import field_sync as relay
from test_field_checks import trip


class CommunityPipeline(unittest.TestCase):
    def test_delivery_replay_and_revalidation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            key = {"seed": os.urandom(16).hex(), "reader": "fake"}
            aes = AESGCM(bytes.fromhex(relay.sha("seal:" + key["seed"])))
            packets = {}
            for _ in range(2):
                nonce = os.urandom(12)
                body = nonce + aes.encrypt(nonce, trip(1, "service", "40410", "-117"), None)
                packets[hashlib.sha256(body).hexdigest()] = body

            def deliver(op, reader, item=None):
                self.assertEqual(reader, "fake")
                if op == "list":
                    return list(packets)
                if op == "get":
                    return packets[item]
                self.assertEqual(op, "ack")
                self.assertTrue(list((root/"inbox").glob("*.csv")))
                del packets[item]

            with patch.object(relay, "request", deliver), patch.object(checks, "wake", threading.Event()):
                self.assertEqual(relay.pull(key, lambda raw: checks.accept(raw, root)), (1, 0))
                self.assertTrue(checks.wake.is_set())
            self.assertFalse(packets)
            files = list((root/"inbox").glob("*.csv"))
            self.assertEqual(len(files), 1)
            # Same independent observations, two successive V3 versions.
            for run, prediction, error in [("run-one", -87, 30), ("run-two", -116, 1)]:
                model = root/run/"predictions.csv"
                model.parent.mkdir()
                model.write_text("km,lat,lng,family,tech,estimated_dbm\n"
                                 f"0,17.384885,78.486691,airtel,4G,{prediction}\n")
                report = checks.scan(root, files, {"route":model}, root/"missing.csv")
                route = report["routes"]["route"]
                self.assertEqual(route["run"], run)
                self.assertEqual(route["layers"]["airtel 4G"]["mae"], error)
                self.assertNotIn("17.384885", json.dumps(report))


if __name__ == "__main__":
    unittest.main()

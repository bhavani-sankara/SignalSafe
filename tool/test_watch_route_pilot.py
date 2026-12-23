import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import watch_route_pilot as watcher


class PublishTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.out = Path(temp.name)
        self.state = self.out/'refresh'
        self.stage = self.state/'version-test'
        self.stage.mkdir(parents=True)
        for folder, label in [(self.out,'old'),(self.stage,'new')]:
            for name in watcher.ARTIFACTS:
                (folder/name).write_text(label)
            (folder/'validation.csv').write_text('family,tech\nairtel,4G\njio,5G\n')

    def publish(self):
        watcher.publish(self.stage,self.out,self.state,{})

    def test_valid_snapshot(self):
        self.publish()
        self.assertEqual((self.out/'pilot.joblib').read_text(),'new')
        self.assertEqual((self.state/'initial/pilot.joblib').read_text(),'old')
        self.assertEqual(watcher.load(self.state/'current.json')['version'],self.stage.name)

    def test_missing_layer(self):
        (self.stage/'validation.csv').write_text('family,tech\njio,5G\n')
        with self.assertRaises(ValueError):
            self.publish()
        self.assertEqual((self.out/'pilot.joblib').read_text(),'old')

    def test_rollback_if_pointer_write_fails(self):
        with patch.object(watcher,'write_json',side_effect=OSError('simulated failure')):
            with self.assertRaises(OSError):
                self.publish()
        for name in watcher.ARTIFACTS:
            self.assertEqual((self.out/name).read_bytes(),(self.state/'initial'/name).read_bytes())
        self.assertFalse((self.state/'current.json').exists())


if __name__ == '__main__':
    unittest.main()

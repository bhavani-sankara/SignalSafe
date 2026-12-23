import unittest

from collection_progress import group_eta, pace, progress


class ProgressTest(unittest.TestCase):
    def test_rate_needs_history(self):
        history = [dict(at=0, drive=10)]
        self.assertIsNone(pace(history, dict(at=59, drive=11), 'drive'))
        self.assertEqual(pace(history, dict(at=60, drive=11), 'drive'), 60)

    def test_stale_rate_discarded(self):
        history = [dict(at=0, drive=10), dict(at=100, drive=20)]
        self.assertEqual(pace(history, dict(at=400, drive=20), 'drive'), 0)

    def test_suppressed_estimates(self):
        for rate, running, waiting in [(0, True, False), (2, False, False), (2, True, True)]:
            self.assertIsNone(progress('a', 1, 2, '', rate, running, waiting=waiting)['seconds'])

    def test_incomplete_inventory(self):
        self.assertEqual(progress('a', 0, 0, '')['status'], 'No inventory')
        self.assertEqual(progress('a', 2, 2, '', issues=1)['status'], 'Checked')

    def test_parallel_operators(self):
        parts = [progress('a', 1, 3, '', 2, True), progress('b', 1, 3, '', 1, True),
                 progress('c', 3, 3, '')]
        self.assertEqual(group_eta(parts), 7200)
        self.assertIsNone(group_eta(parts + [progress('d', 1, 3, '')]))

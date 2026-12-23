import unittest
import tempfile
from pathlib import Path
from unittest.mock import patch

import telangana as tg
import v4_data
from study import write


class TelanganaTest(unittest.TestCase):
    def setUp(self):
        root=Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.source=root/'prepared'
        self.source.mkdir()
        (root/'points').mkdir()
        self.enterContext(patch.multiple(tg,ROOT=root,TRAI=root))
        self.enterContext(patch.object(v4_data,'SOURCE',self.source))
        self.fit=self.enterContext(patch.object(tg,'fit'))
        self.state=dict(total=10,done=9,buffered=0)
        self.enterContext(patch.object(tg,'counts',return_value=self.state))

    def test_training_handoff(self):
        self.assertFalse(tg.check())
        self.fit.assert_called_once_with([],False)
        self.fit.reset_mock()
        write(tg.ROOT/'current.json',dict(inputs=dict(final=False)))
        self.assertFalse(tg.check())
        self.state.update(done=10,buffered=1)
        self.assertFalse(tg.check())
        self.state.update(buffered=0)
        (tg.TRAI/'points'/'first.parquet').touch()
        self.assertFalse(tg.check())
        self.fit.assert_not_called()
        (tg.TRAI/'points'/'later-india.parquet').touch()
        prepared=self.source/'first.parquet'
        prepared.touch()
        self.assertTrue(tg.check())
        self.fit.assert_called_once_with([prepared],True)
        write(tg.ROOT/'current.json',dict(inputs=dict(final=True)))
        self.assertTrue(tg.check())
        self.fit.assert_called_once()

    def test_projection_accounts_for_early_leaf_checks(self):
        levels={14:dict(done=1,todo=1),15:dict(done=2,todo=2)}
        self.assertEqual(tg.projected_left(levels,{14:1}),7)
        levels[15]['todo']=10
        self.assertEqual(tg.projected_left(levels,{14:1}),11)

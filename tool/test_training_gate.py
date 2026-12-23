import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import pyarrow as pa
import pyarrow.parquet as pq
import collection_progress as progress
import training_gate as gate
import v4_train as trainer


class HandoffTest(unittest.TestCase):
    def setUp(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        root, trai = base/'v4', base/'trai'
        root.mkdir()
        (trai/'points').mkdir(parents=True)
        self.enterContext(patch.multiple(gate, ROOT=root, BASE=base,
            PAUSE=root/'pause-training', REQUEST=root/'train-after-downloads.json'))
        self.enterContext(patch.object(progress, 'TRAI', trai))
        self.enterContext(patch.object(trainer, 'ROOT', root))
        self.enterContext(patch.object(trainer, 'inputs', return_value={'files':1,'code':'test'}))
        self.run_model = self.enterContext(patch.object(trainer, 'run'))
        self.s = dict(maps={op:dict(cached=1) for op in progress.OPS},
            grid=[[1,2,8]], trees={}, survey=dict(total=4), points=2)
        self.enterContext(patch.object(progress, 'sample', return_value=self.s))
        self.row = dict(name='drive',done=1,total=1)
        self.enterContext(patch.object(progress, 'report', return_value=dict(sources=[self.row])))
        self.db = sqlite3.connect(trai/'queue.sqlite')
        self.addCleanup(self.db.close)
        self.db.execute('create table jobs(state text,payload blob)')
        self.db.execute("insert into jobs values('done',null)")
        self.db.commit()
        self.batch = base/'operator_india/observations/part.parquet'
        self.batch.parent.mkdir(parents=True)
        for p in [self.batch,trai/'points/part.parquet']:
            pq.write_table(pa.table(dict(x=[1,2])),p)
        gate.PAUSE.touch()
        gate.arm()

    def test_pending_and_buffered(self):
        for state,payload in [('todo',None),('done',b'buffered')]:
            with self.db:
                self.db.execute('update jobs set state=?, payload=?',(state,payload))
            trainer.check_training()
            self.assertTrue(gate.PAUSE.exists())
        self.run_model.assert_not_called()

    def test_failures_and_partial_inventory_wait(self):
        for state in ['failed','blocked','pending']:
            self.s['maps']['vi']={state:1}
            self.assertTrue(gate.waiting_for())
        self.s['maps']['vi']={'unavailable':1,'review':1}
        self.row['done']=0
        self.assertTrue(gate.waiting_for())
        self.row['done']=1
        self.s['grid'][0][2]=7
        self.assertTrue(gate.waiting_for())
        self.s['grid'][0][2]=8
        self.assertIsNone(gate.waiting_for())
        self.s['points']=3
        self.assertTrue(gate.waiting_for())
        self.s['points']=2
        self.batch.unlink()
        self.assertTrue(gate.waiting_for())

    def test_manual_controls(self):
        gate.REQUEST.unlink()
        trainer.check_training()
        gate.arm()
        (gate.ROOT/'stop').touch()
        trainer.check_training()
        (gate.ROOT/'stop').unlink()
        gate.write(gate.REQUEST,dict(pause_ns=0))
        trainer.check_training()
        self.run_model.assert_not_called()
        self.assertTrue(gate.PAUSE.exists())

    def test_retry_then_consume_request(self):
        self.run_model.side_effect = [RuntimeError('transient'),None]
        with self.assertRaises(RuntimeError):
            trainer.check_training()
        self.assertTrue(gate.REQUEST.exists())
        trainer.check_training()
        self.assertFalse(gate.REQUEST.exists())
        self.assertFalse(gate.PAUSE.exists())
        gate.PAUSE.touch()
        trainer.check_training()
        self.assertEqual(self.run_model.call_count,2)

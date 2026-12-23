"""Fit an offline, per-carrier spatial fallback to the bundled IDT snapshot."""
from pathlib import Path
import struct
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.append(str(ROOT / 'build/trai/deps'))
import numpy as np
from sklearn.ensemble import ExtraTreesRegressor
from sklearn.model_selection import GroupShuffleSplit

ASSETS = ROOT / 'assets/history'
TREES = 12


def fit(x, y):
    return ExtraTreesRegressor(n_estimators=TREES, min_samples_leaf=8,
                               max_depth=24, random_state=42).fit(x, y)


def train(validate=False):
    rows = np.fromfile(ASSETS / 'india.bin', offset=4,
                       dtype=[('key','<u4'), ('dbm','<i2'), ('n','<u4'), ('dates','V6')])
    rows = rows[(rows['n'] > 0) & (rows['dbm'] >= -1500) & (rows['dbm'] <= -300)]
    output = bytearray(struct.pack('<4sI', b'RSS1', TREES))
    for op, name in enumerate(['airtel','bsnl','jio','vi']):
        subset = rows[rows['key'] % 8 // 2 == op]
        # Same target as the app: strongest measured technology median per cell.
        grid, starts = np.unique(subset['key'] // 8, return_index=True)
        if len(grid) < 100:
            raise ValueError(f'Too few independent cells for {name}')
        y = np.maximum.reduceat(subset['dbm'], starts)
        x = np.column_stack((grid // 16000, grid % 16000))
        if validate:
            # Hold out entire ~5 km blocks, including all technologies.
            groups = (x[:,0] // 20) * 16000 + x[:,1] // 20
            tr, te = next(GroupShuffleSplit(n_splits=1, test_size=.2, random_state=42)
                          .split(x, y, groups))
            pred = fit(x[tr], y[tr]).predict(x[te])
            band = lambda a: np.digitize(a, [-1100, -950])
            print(name, len(grid), len(te), 'held out, MAE dB', round(abs(pred-y[te]).mean()/10,2),
                  'baseline', round(abs(np.median(y[tr])-y[te]).mean()/10,2),
                  'band accuracy', round((band(pred)==band(y[te])).mean(),3))
        for estimator in fit(x, y).estimators_:
            tree = estimator.tree_
            output.extend(struct.pack('<I', tree.node_count))
            for i in range(tree.node_count):
                # Pre-order traversal: left child follows parent. Inputs are integers.
                if tree.children_left[i] < 0:
                    output.extend(struct.pack('<hHI', round(tree.value[i,0,0]), 0, 0))
                else:
                    assert tree.children_left[i] == i+1
                    output.extend(struct.pack('<hHI', tree.feature[i], int(tree.threshold[i]),
                                              tree.children_right[i]))
    target = ASSETS / 'regional.bin'
    tmp = target.with_suffix('.tmp')
    tmp.write_bytes(output)
    tmp.replace(target)


if __name__ == '__main__':
    train(validate=True)

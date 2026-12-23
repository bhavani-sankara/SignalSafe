"""Offline regression checks for nationwide weak-signal evidence."""
import json
import pandas as pd
from india_evidence import ROOT, summarize


def check():
    rows = []
    def drive(cell,operator='jio',tech='4G',day=1,n=3,dbm=-120):
        for second in range(n):
            rows.append(dict(a=cell,b=1,lat=16.,lng=78.,family=operator,tech=tech,
                             stamp=pd.Timestamp(2026,1,day,0,0,second),dbm=dbm))
    drive(1,n=1)
    drive(1,n=1)
    drive(1,n=1)
    drive(2)
    drive(2,tech='5G')
    drive(3)
    drive(3,'airtel',day=2)
    drive(4)
    drive(4,'vi')
    drive(4,'bsnl',dbm=-110)
    drive(5)
    drive(5,'airtel')
    drive(6)
    drive(6,day=2)
    drive(7)
    drive(7,day=2,dbm=-90)
    drive(8,dbm=-110)
    bins = summarize(pd.DataFrame(rows))
    assert set(bins[bins.operators>=2].a)=={5}
    assert set(bins[bins.weak_days>=2].a)=={6}
    assert not bins.loc[bins.a.isin([1,7,8]),'candidate'].any()
    assert summarize(pd.DataFrame(rows[:3])).candidate.sum()==0
    state = json.loads((ROOT/'evidence.json').read_bytes())
    weak = pd.read_csv(ROOT/'weak_signal.csv')
    comparisons = pd.read_csv(ROOT/'map_matches.csv')
    assert len(weak)==state['weak'] and len(comparisons)==state['matched']
    assert len(weak.drop_duplicates(['a','b']))==state['locations']
    assert (weak.times>=3).all() and (weak.dbm<-110).all()
    assert (weak.mapped==1).sum()==state['over']
    assert len(weak[weak.operators>=2].drop_duplicates(['a','b']))==state['multi']
    for score in state['scores'].values():
        assert score['tested']==sum(score[k] for k in ('tp','fp','tn','fn'))
        assert score['over']<=score['fp']
    print('Independent evidence checks passed')


if __name__=='__main__':
    check()

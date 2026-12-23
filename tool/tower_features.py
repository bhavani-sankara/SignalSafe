"""Independent site-proximity features. Generic mobile tags never assert an operator or radio."""
import numpy as np
import pandas as pd
from scipy.spatial import cKDTree
from remote_radio import sphere
from study import BASE

ROOT=BASE/'tower_updates'

def leads(data,legacy):
    # Descriptive audit only. Includes test observations, never model features.
    records=[]
    d=data[(data.tech=='5G')&(data.source=='IDT')&(data.dbm>=-85)&
           (data.day>='2025-01-01')]
    for op,rows in d.groupby('family'):
        sites=legacy[(legacy.family==op)&(legacy.radio=='LTE')].reset_index(drop=True)
        if sites.empty: continue
        tree=cKDTree(sphere(sites[['lat','long']].to_numpy()))
        distance,index=tree.query(sphere(rows[['lat','lng']].to_numpy()))
        matches=rows.assign(site=index,offset_m=distance*1000)[distance<=.25]
        for site,g in matches.groupby('site'):
            if g.day.nunique()<2: continue
            records.append(dict(operator=op,legacy_LTE_lat=sites.lat.iloc[site],
                legacy_LTE_lon=sites.long.iloc[site],days=int(g.day.nunique()),
                first=g.day.min(),last=g.day.max(),nearest_m=round(g.offset_m.min(),1),
                status='Strong 5G nearby - unverified site'))
    return pd.DataFrame(records,columns=['operator','legacy_LTE_lat','legacy_LTE_lon','days',
        'first','last','nearest_m','status'])
COLUMNS=['mapped_mobile_km','mapped_mobile_5km','mapped_operator_km',
         'mapped_recent_km','legacy_technology_km','additional_technology_km',
         'additional_technology_5km','tower_match_250m']
def near(query,rows):
    if not len(rows):
        return np.full(len(query),50.),np.zeros(len(query))
    tree=cKDTree(sphere(rows[['lat','lon']].drop_duplicates().to_numpy()))
    return tree.query(query)[0].clip(max=50),tree.query_ball_point(query,5,return_length=True)

def context(ll,op,tech,legacy,fresh):
    query=sphere(ll)
    radio='NR' if tech=='5G' else 'LTE'
    osm=fresh[fresh.source=='OSM']
    named=osm[osm.family==op]
    recent=osm[osm.date>'2023-04-17']
    same=fresh[(fresh.family==op)&(fresh.radio==radio)]
    old=legacy[(legacy.family==op)&(legacy.radio==radio)].rename(columns={'long':'lon'})
    generic,count=near(query,osm)
    specific,_=near(query,named)
    updated,_=near(query,recent)
    historical,_=near(query,old)
    extra,around=near(query,same)
    # Evidence of co-location only. Do not infer the operator of a generic mast.
    match=np.zeros(len(ll))
    if len(old) and len(osm):
        d,_=near(sphere(old[['lat','lon']].to_numpy()),osm)
        aligned=old[d<=.25]
        match=near(query,aligned)[0]<=5
    return np.c_[generic,count,specific,updated,historical,extra,around,match]

def summarize(fresh,legacy):
    osm=fresh[fresh.source=='OSM'].drop_duplicates(['lat','lon'])
    q=sphere(osm[['lat','lon']].to_numpy())
    d,_=near(q,legacy.rename(columns={'long':'lon'}))
    return dict(mapped=len(osm),near=int((d<=.25).sum()),distant=int((d>1).sum()),
                nr=int((legacy.radio=='NR').sum()),named=int(fresh[(fresh.family!='unknown')&(fresh.source=='OSM')].drop_duplicates(['lat','lon']).shape[0]))

"""Low-rate public test routes. Never replay private route searches."""
import math
import re
import time
from pathlib import Path
import requests
from study import BASE, write

STATE=BASE/'v5'/'directions.json'
CASES={
    'hyderabad-srisailam':((17.385,78.4867),(16.0733,78.8684)),
    'bengaluru-mysuru':((12.9716,77.5946),(12.2958,76.6394)),
}

def check(url,key,start,end):
    a,b=({'lat':y,'lng':x} for y,x in (start,end))
    result={'ok':False,'checked':time.time()}
    try:
        res=requests.post(url+'/functions/v1/route',json={'from':a,'to':b,'mode':'car','alternatives':False},
            headers={'apikey':key,'Authorization':'Bearer '+key},timeout=(4,18),allow_redirects=False)
        result.update(status=res.status_code,seconds=round(res.elapsed.total_seconds(),2))
        if res.status_code!=200: return result
        body=res.json()
        route=body['routes'][0]
        points=route['points']
        if len(points)<2 or not route['steps'] or not 0<route['distanceKm']<1000 or not route['durationMin']>0:
            return result
        for p,q in ((points[0],start),(points[-1],end)):
            if not math.dist(p,q)<.025: return result
        result.update(ok=True,km=round(route['distanceKm'],1),provider=body.get('provider','Unknown'))
    except (requests.RequestException,ValueError,KeyError,IndexError,TypeError) as e:
        result['error']=type(e).__name__
    return result

def watch():
    import json
    while True:
        try:
            old=json.loads(STATE.read_text()) if STATE.exists() else {}
            if time.time()>=old.get('next',0):
                config=(Path(__file__).resolve().parents[1]/'lib/backend/backend_config.dart').read_text(encoding='utf8')
                url,key=[re.search(name+r"\s*=\s*'([^']+)'",config)[1] for name in ('defaultUrl','defaultKey')]
                routes={k:check(url,key,*pair) for k,pair in CASES.items()}
                good=all(r['ok'] for r in routes.values())
                retry=not good and not old.get('retry')
                write(STATE,dict(routes=routes,next=time.time()+(1800 if retry else 21600),retry=retry))
        except (OSError,ValueError,TypeError):
            pass
        time.sleep(60)

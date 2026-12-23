"""Read-only nationwide collection monitor with independent sampling."""
import csv
import json
import os
import sqlite3
import time
import threading
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

import psutil
import field_checks
import field_sync
import route_history
import collection_progress
from india_elevation import ROOT as DEM

BASE = Path(__file__).resolve().parents[1]
TRAI = BASE/'data/trai/india'
PORT = 8765
V4 = BASE/'data/india/v4'
NATIONAL = V4.parent/'operator_india'
REMOTE = V4.parent/'remote'
V5 = V4.parent/'v5'
TOWERS=V4.parent/'tower_updates'


def workers():
    found = set()
    for p in psutil.process_iter(['name']):
        if (p.info['name'] or '').lower() not in ('python.exe','pythonw.exe','python','python3'):
            continue
        try:
            args = p.cmdline()
            if Path(p.cwd()).resolve() != BASE:
                continue
            for arg in args[1:]:
                if arg.endswith('.py'):
                    if Path(arg).stem != 'watch_route_pilot' or 'watch' in args:
                        found.add(Path(arg).stem)
                    break
        except (psutil.Error,OSError):
            pass
    return found


def read(path):
    return json.loads(path.read_bytes())


latest = None


def collect():
    global latest
    while True:
        try:
            sample = collection_progress.report(workers())
            sample['waitingForIndia'] = (V4/'train-after-downloads.json').is_file()
            if (TRAI/'telangana.geojson').exists():
                try:
                    import telangana
                    sample['telangana'] = telangana.dashboard(sample['sources'][0])
                except Exception:
                    traceback.print_exc()
            latest = sample
        except (OSError,ValueError,KeyError,sqlite3.Error):
            traceback.print_exc()
        time.sleep(10)


class Handler(BaseHTTPRequestHandler):
    def reply(self,code,result):
        body = json.dumps(result,allow_nan=False).encode()
        self.send_response(code)
        self.send_header('Content-Type','application/json')
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length',str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path not in ('/api/field','/api/pair'): return self.send_error(404)
        host = self.headers.get('Host')
        if (host not in (f'127.0.0.1:{PORT}',f'localhost:{PORT}')
                or self.headers.get('Origin') != 'http://'+host
                or self.headers.get('X-SignalSafe') != 'field'
                or self.headers.get_content_type() != ('text/csv' if self.path=='/api/field' else 'application/json')):
            return self.reply(403,dict(error='Submit from the local dashboard.'))
        if self.path=='/api/pair':
            try:
                return self.reply(200,dict(code=field_sync.pairing()))
            except Exception:
                return self.reply(503,dict(error='Receiver keys unavailable for this Windows user.'))
        if self.path=='/api/field':
            try:
                length=int(self.headers.get('Content-Length','0'))
                if not 0<length<=field_checks.LIMIT:
                    raise ValueError()
                raw=self.rfile.read(length)
                if len(raw)!=length:
                    raise ValueError()
                return self.reply(200,field_checks.accept(raw))
            except (csv.Error,ValueError,OverflowError):
                return self.reply(400,dict(error='Use an original Field CSV up to 4 MB with a supported Indian SIM and real GPS fixes within 35 m accuracy.'))
            except OSError:
                return self.reply(503,dict(error='Check local disk space and retry.'))
    def do_GET(self):
        if self.headers.get('Host') not in (f'127.0.0.1:{PORT}',f'localhost:{PORT}'):
            return self.send_error(403)
        if self.path == '/':
            body = Path(__file__).with_name('live_dashboard.html').read_bytes()
            mime = 'text/html'
        elif self.path == '/tiles.json':
            path=V4.parent/'nationwide'/self.path[1:]
            if not path.exists(): return self.reply(404,dict(error='Report pending'))
            body=path.read_bytes()
            mime='application/json'
        elif self.path in ('/india_h3.parquet','/field_h3.parquet','/field_models.csv','/v4.parquet','/risk/short.csv','/nr-leads.csv') or self.path.startswith(('/risk-','/radio-','/v5-')):
            import shutil
            path=field_checks.ROOT/self.path[1:]
            if self.path.startswith('/v5-'):
                if not (V5/'current.json').exists(): return self.send_error(404)
                manifest=read(V5/'current.json')
                exports={'/v5-'+key+'.csv':key+'.csv' for key in manifest['routes']}
                exports['/v5-validation.parquet']='validation.parquet'
                if self.path not in exports: return self.send_error(404)
                path=V5/manifest['folder']/exports[self.path]
            elif self.path.startswith('/radio-') or self.path=='/nr-leads.csv':
                if not (REMOTE/'current.json').exists():
                    return self.send_error(404)
                manifest=read(REMOTE/'current.json')
                exports={'/radio-'+key+'.csv':key+'.csv' for key in manifest['routes']}
                exports['/nr-leads.csv']='nr-leads.csv'
                if self.path not in exports:
                    return self.send_error(404)
                path=REMOTE/manifest['folder']/exports[self.path]
            elif self.path in ('/v4.parquet','/risk/short.csv') or self.path.startswith('/risk-'):
                if not (V4/'current.json').exists():
                    return self.send_error(404)
                manifest=read(V4/'current.json')
                exports={'/risk-'+key+'.csv' for key in ['india',*manifest['routes']]}|{'/risk/short.csv'}
                if self.path!='/v4.parquet' and self.path not in exports:
                    return self.send_error(404)
                filename={'/v4.parquet':'dataset.parquet','/risk/short.csv':'weak-bursts.csv'}.get(self.path,self.path[1:])
                path=V4/manifest['folder']/filename
            try:
                stream=path.open('rb')
            except FileNotFoundError:
                return self.send_error(404)
            with stream:
                self.send_response(200)
                self.send_header('Content-Type','text/csv' if path.suffix=='.csv' else 'application/octet-stream')
                self.send_header('Content-Disposition','attachment; filename="'+path.name+'"')
                self.send_header('Content-Length',str(os.fstat(stream.fileno()).st_size))
                self.send_header('Cache-Control','no-store')
                self.send_header('Cross-Origin-Resource-Policy','same-origin')
                self.end_headers()
                shutil.copyfileobj(stream,self.wfile)
            return
        elif self.path in ('/service_gaps.csv','/SignalSafe-Field.apk','/SignalSafe.apk','/SignalSafe-Forecast.apk'):
            apk=self.path.endswith('.apk')
            path=(BASE/'build/field' if apk else field_checks.ROOT)/self.path[1:]
            if not path.is_file():
                return self.send_error(404)
            body=path.read_bytes()
            mime='application/vnd.android.package-archive' if apk else 'text/csv; charset=utf-8'
        elif self.path in ('/weak_signal.csv','/map_matches.csv'):
            path = NATIONAL/self.path[1:]
            if not path.is_file():
                return self.send_error(404)
            body = path.read_bytes()
            mime = 'text/csv; charset=utf-8'
        elif urlsplit(self.path).path == '/api/status':
            current = latest
            if current is None or time.time()-current['at']>45:
                return self.reply(503,dict(error='Waiting for a fresh sample'))
            return self.reply(200,current)
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type',mime if mime.startswith('application/vnd') or 'charset=' in mime else mime+'; charset=utf-8')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('Cross-Origin-Resource-Policy','same-origin')
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self,*args):
        pass



def start_collection():
    from regional import start
    running=workers()
    tasks=[
        ('national_monitor',V4.parent/'nationwide',[]),
        ('trai_india',TRAI,['run']),
        ('india_elevation',DEM,['run']),
        ('india_operator_maps',NATIONAL,[]),
        ('india_evidence',NATIONAL,[]),
        ('udt_india',V4,[]),
    ]
    if (TRAI/'telangana.geojson').is_file():
        tasks.append(('telangana',V4/'telangana',[]))
    if (V4/'train-after-downloads.json').is_file():
        tasks.append(('v4_train',V4,[]))
    for worker,folder,args in tasks:
        if worker in running or any((folder/f).exists() for f in ('pause','stop')):
            continue
        if worker=='udt_india' and (V4/'pause-udt').exists(): continue
        if worker=='india_operator_maps' and (NATIONAL/'complete').exists(): continue
        start(worker,args,folder)


if __name__ == '__main__':
    server=ThreadingHTTPServer(('127.0.0.1',PORT),Handler)
    if os.name=='nt': start_collection()
    threading.Thread(target=collect,daemon=True).start()
    threading.Thread(target=route_history.watch,daemon=True).start()
    server.serve_forever()

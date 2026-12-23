"""Replay the real Flutter route pipeline on an APK's offline assets."""
import json,sys,zipfile,subprocess,hashlib,shutil,time
from pathlib import Path
from study import catalog,folder,write,BASE

def replay(apk):
    root=BASE.parents[1]
    work=root/'build/apk-replay'
    work.mkdir(exist_ok=True)
    paths={k:str(folder(k)/'route.json') for k,v in catalog()[0].items() if v.get('endpoints') and (folder(k)/'route.json').is_file()}
    write(work/'routes.json',paths)
    with zipfile.ZipFile(apk) as z:
        for name in ('evidence.bin','india.bin'):
            (work/name).write_bytes(z.read('assets/flutter_assets/assets/history/'+name))
    (work/'results.json').unlink(missing_ok=True)
    subprocess.run([shutil.which('flutter'),'test','--no-pub','tool/apk_replay_test.dart','-r','expanded'],cwd=root,check=True)
    report=dict(sha256=hashlib.sha256(apk.read_bytes()).hexdigest(),at=time.time(),routes=json.loads((work/'results.json').read_bytes()))
    write(work/'verified.json',report)
    print(report)

if __name__=='__main__':
    replay(Path(sys.argv[1] if len(sys.argv)>1 else 'build/field/SignalSafe.apk'))

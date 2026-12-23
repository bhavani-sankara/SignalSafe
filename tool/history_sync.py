"""Monitor the cloud IDT publisher. Local signing is reserved for disaster recovery."""
import base64
import sys

import requests
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from field_sync import checks, protect

KEY = checks.ROOT / "history-v1.dpapi"
URL = "https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/coverage-history"
status = {"phase": "Checking"}


def cloud_status():
    global status
    try:
        token=(checks.ROOT/'history-job.env').read_text().strip().split('=',1)[1]
        response=requests.post(URL.replace('coverage-history','history-worker'),
            headers={'x-job':token},json={'op':'status'},timeout=12,allow_redirects=False)
        response.raise_for_status()
        data=response.json()
        status=dict(phase=data.get('problem') or ('Published' if data['published'] else 'Starting'),
            published=data['published'], pending=data['pending'], cells=data['cells'],
            bytes=data['size'], requests=data['requests'],last_run=data['last_run'])
        regional=requests.post(URL.replace('coverage-history','history-regions'),
            headers={'x-job':token},json={'op':'status'},timeout=12,allow_redirects=False)
        if regional.ok:
            status['regional']=regional.json()
    except (OSError,ValueError,KeyError,requests.RequestException):
        status={'phase':'Cloud status unavailable'}


def identity(init=False):
    if init and not KEY.exists():
        KEY.parent.mkdir(parents=True, exist_ok=True)
        key = rsa.generate_private_key(public_exponent=65537, key_size=3072)
        with KEY.open("xb") as out:
            out.write(protect(key.private_bytes(serialization.Encoding.DER,
                serialization.PrivateFormat.PKCS8, serialization.NoEncryption()), True))
    return serialization.load_der_private_key(protect(KEY.read_bytes(), False), None)


if __name__=="__main__":
    if "--init" in sys.argv:
        print(base64.b64encode(identity(True).public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)).decode())
    else:
        cloud_status()
        print(status)

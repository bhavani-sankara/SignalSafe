"""Encrypted community queue. No account names, JWTs or device secrets enter this process."""
import base64
import json
import os
import threading
import time
import uuid
from pathlib import Path

import requests
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

import field_checks as checks
import field_sync as relay

URL = relay.URL.rsplit("/",1)[0]+"/community-drive"
KEY = checks.ROOT/"community-private.dpapi"
STATUS = {"phase":"Starting"}
OAEP = padding.OAEP(mgf=padding.MGF1(hashes.SHA256()),algorithm=hashes.SHA256(),label=None)


def private_key():
    return serialization.load_der_private_key(relay.protect(KEY.read_bytes(),False),password=None)


def provision():
    if not KEY.exists():
        key = rsa.generate_private_key(public_exponent=65537,key_size=3072)
        der = key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
        with KEY.open("xb") as f:
            f.write(relay.protect(der,True))
    public = private_key().public_key().public_bytes(serialization.Encoding.DER,
                                                     serialization.PublicFormat.SubjectPublicKeyInfo)
    return base64.b64encode(public).decode("ascii")


def request(op, item=None, ids=None):
    params = {"op":op}
    if item:
        params["id"]=item
    r=requests.post(URL,params=params,json=ids,headers={"X-Field-Key":relay.credentials()["reader"]},
                    timeout=(8,35),allow_redirects=False)
    if r.status_code!=200:
        raise ValueError("Community receiver unavailable")
    return r.json()


def checked(s):
    if str(uuid.UUID(s))!=s:
        raise ValueError("Invalid identifier")
    return s


def unseal(key, body, trip):
    data=base64.b64decode(body,validate=True)
    secret=key.decrypt(data[:384],OAEP)
    return AESGCM(secret).decrypt(data[384:396],data[396:],trip.encode("ascii"))


def receive(root,key,call):
    # Keep community uploads in their own directory, outside manual and pilot data.
    community=root/"community"
    community.mkdir(parents=True,exist_ok=True)
    received=invalid=0
    for item in call("list"):
        packet=checked(item["id"])
        grant=checked(item["grant_id"])
        trip=checked(item["trip"])
        envelope=call("get",packet)
        if not envelope:
            continue
        try:
            raw=unseal(key,envelope["body"],trip)
            if len(raw)>1048576 or checks.parse(raw)[0]!=trip:
                raise ValueError("Trip mismatch")
            # Bind session IDs to the grant so one account cannot replace another's trip.
            local=str(uuid.uuid5(uuid.UUID(grant),trip))
            raw=raw.replace(trip.encode(),local.encode())
            result=checks.accept(raw,community/grant)
            received+=int(not result["duplicate"])
        except (ValueError,InvalidTag,OverflowError,checks.csv.Error):
            # Ineligible GPS, unsupported networks and malformed submissions cannot
            # block later contributors. Keep no raw or quarantined GPS on rejection.
            invalid+=1
        call("ack",packet)
    grants=[checked(p.name) for p in community.iterdir() if p.is_dir() and not p.is_symlink()]
    removed=0
    for i in range(0,len(grants),200):
        batch=grants[i:i+200]
        revoked=call("revoked",ids=batch)
        if not isinstance(revoked,list) or not set(revoked)<=set(batch):
            raise ValueError("Invalid withdrawal response")
        for grant in revoked:
            folder=community/grant
            inbox=folder/"inbox"
            if inbox.resolve().parent!=folder.resolve() or folder.resolve().parent!=community.resolve():
                raise ValueError("Unexpected folder")
            for path in inbox.glob("*.csv*"):
                if path.suffixes in ([".csv"],[".csv",".gz"]) and checked(path.name.split(".")[0]):
                    path.unlink()
                    removed+=1
            (folder/"receipts.sqlite").unlink(missing_ok=True)
            if inbox.exists() and not any(inbox.iterdir()):
                inbox.rmdir()
            if not any(folder.iterdir()):
                folder.rmdir()
    if removed or received:
        checks.wake.set()
    return received,invalid,removed


def watch():
    global STATUS
    totals=[0,0,0]
    while KEY.exists():
        try:
            delta=receive(checks.ROOT,private_key(),request)
            totals=[a+b for a,b in zip(totals,delta)]
            STATUS=dict(phase="Connected",at=time.time(),received=totals[0],invalid=totals[1],removed=totals[2])
        except Exception as e:
            STATUS=dict(phase="Retrying",error=type(e).__name__)
        time.sleep(120)


if __name__=="__main__":
    import sys
    if sys.argv[1:]==["provision"]:
        print(provision())

"""Receiver for encrypted SignalSafe Field sessions. Secrets stay outside the repository."""
import ctypes
import hashlib
import json
import os
import re
import secrets
import time

import requests
import field_checks as checks

URL="https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/field-sync"
KEYS=checks.ROOT/"receiver.dpapi"
status={"phase":"Not configured"}


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def protect(raw,encrypt):
    class Blob(ctypes.Structure):
        _fields_=[("size",ctypes.c_uint32),("data",ctypes.c_void_p)]
    buf=ctypes.create_string_buffer(raw)
    src=Blob(len(raw),ctypes.addressof(buf))
    dst=Blob()
    api=ctypes.windll.crypt32
    func=api.CryptProtectData if encrypt else api.CryptUnprotectData
    if not func(ctypes.byref(src),None,None,None,None,1,ctypes.byref(dst)):
        raise ctypes.WinError()
    try:
        return ctypes.string_at(dst.data,dst.size)
    finally:
        ctypes.windll.kernel32.LocalFree(ctypes.c_void_p(dst.data))


def credentials():
    return json.loads(protect(KEYS.read_bytes(),False))


def pairing():
    seed=credentials()["seed"]
    return seed+sha("check:"+seed)[:4]


def provision():
    checks.ROOT.mkdir(parents=True,exist_ok=True)
    if not KEYS.exists():
        raw=json.dumps(dict(seed=secrets.token_hex(16),reader=secrets.token_hex(32))).encode()
        with KEYS.open("xb") as f:
            f.write(protect(raw,True))
    c=credentials()
    with (checks.ROOT/"field-hashes.env").open("w") as f:
        f.write("FIELD_WRITE_HASH="+sha(sha("send:"+c["seed"]))+"\n")
        f.write("FIELD_READ_HASH="+sha(c["reader"])+"\n")


def request(op,key,item=None,body=None):
    params={"op":op}
    if item:
        params["id"]=item
    r=requests.post(URL,params=params,headers={"X-Field-Key":key,"Content-Type":"application/octet-stream"},
                    data=body,timeout=(10,30),allow_redirects=False)
    if r.status_code!=200:
        raise ValueError(r.status_code)
    return r.content if op=="get" else r.json()


def pull(c,importer=checks.accept):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    aes=AESGCM(bytes.fromhex(sha("seal:"+c["seed"])))
    reader=c["reader"]
    entries=request("list",reader)
    imported=errors=0
    for item in entries:
        try:
            if not re.fullmatch("[a-f0-9]{64}",item):
                raise ValueError()
            packet=request("get",reader,item)
            if len(packet)>checks.LIMIT+28 or hashlib.sha256(packet).hexdigest()!=item:
                raise ValueError()
            raw=aes.decrypt(packet[:12],packet[12:],None)
            result=importer(raw)
            request("ack",reader,item)
            imported+=int(not result["duplicate"])
        except Exception:
            errors+=1
    return imported,errors


def watch():
    global status
    total=0
    while KEYS.exists():
        try:
            new,errors=pull(credentials())
            total+=new
            status=dict(phase="Connected" if not errors else "Some trips need review",
                        received=total,errors=errors,at=time.time())
        except Exception:
            status=dict(phase="Receiver unavailable · retrying",received=total)
        time.sleep(120)


if __name__=="__main__":
    import sys
    if sys.argv[1:]==["provision"]:
        provision()
    elif sys.argv[1:]==["init"]:
        print(request("init",credentials()["reader"]))

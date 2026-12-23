"""Offline relay regression tests. Never access the deployed bucket."""
import hashlib
import os
import unittest
from unittest.mock import patch
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

import field_sync as relay


class SyncTest(unittest.TestCase):
    def setUp(self):
        self.c=dict(seed="0123456789abcdef0123456789abcdef",reader="test")
        self.box={}
        self.receipts=[]
        mock=patch.object(relay,"request",self.request)
        mock.start()
        self.addCleanup(mock.stop)

    def request(self,op,key,item=None):
        self.assertEqual(key,self.c["reader"])
        if op=="list":
            return list(self.box)
        if op=="get":
            return self.box[item]
        if op=="ack":
            self.receipts.append(item)
            del self.box[item]

    def packet(self,raw):
        key=bytes.fromhex(relay.sha("seal:"+self.c["seed"]))
        nonce=os.urandom(12)
        return nonce+AESGCM(key).encrypt(nonce,raw,None)

    def put(self,b):
        self.box[hashlib.sha256(b).hexdigest()]=b

    def test_android_compatibility(self):
        # Generated with the dummy key in tool/field/Smoke.java.
        self.put(bytes.fromhex("854c909536e18907ff42282a0b576f7e785383b6818b99e0ec790c27851731"))
        seen=[]
        self.assertEqual(relay.pull(self.c,lambda raw: seen.append(raw) or {"duplicate":False}),(1,0))
        self.assertEqual(seen,[bytes([1,2,3])])
        self.assertFalse(self.box)

    def test_retry_and_tamper(self):
        self.put(self.packet(b"trip"))
        self.put(self.packet(b"trip")[:-1])
        def fail(raw):
            raise OSError()
        self.assertEqual(relay.pull(self.c,fail),(0,2))
        self.assertFalse(self.receipts)
        self.assertEqual(relay.pull(self.c,lambda raw: {"duplicate":True}),(0,1))
        self.assertEqual(len(self.receipts),1)


if __name__=="__main__":
    unittest.main()

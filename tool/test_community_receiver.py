import base64
import os
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
import community_receiver as c
from test_field_checks import trip, SID


class ReceiverTests(unittest.TestCase):
    def test_two_accounts_replay_and_withdraw(self):
        key=rsa.generate_private_key(public_exponent=65537,key_size=3072)
        one,two=str(uuid.uuid4()),str(uuid.uuid4())
        queue={}
        revoked=set()
        def send(grant,valid=True):
            nonce=os.urandom(12)
            aes=os.urandom(32)
            body=key.public_key().encrypt(aes,c.OAEP)+nonce+AESGCM(aes).encrypt(nonce,trip(),SID.encode())
            if not valid:
                body=body[:-1]+bytes([body[-1]^1])
            queue[str(uuid.uuid4())]=(grant,base64.b64encode(body).decode())
        def relay(op,item=None,ids=None):
            if op=="list":
                return [dict(id=i,trip=SID,grant_id=v[0]) for i,v in queue.items()]
            if op=="get":return dict(body=queue[item][1])
            if op=="ack":del queue[item]
            if op=="revoked":return list(revoked.intersection(ids))
        with tempfile.TemporaryDirectory() as temp, patch.object(c.checks,"wake"):
            root=Path(temp)
            send(one)
            send(two)
            send(two)
            send(two,False)
            self.assertEqual(c.receive(root,key,relay),(2,1,0))
            self.assertFalse(queue)
            self.assertEqual(len(list(c.checks.trip_files(root))),2)
            revoked.add(one)
            self.assertEqual(c.receive(root,key,relay),(0,0,1))
            self.assertEqual([p.parent.parent.name for p in c.checks.trip_files(root)],[two])
            self.assertFalse((root/"community"/one).exists())


if __name__=="__main__":
    unittest.main()

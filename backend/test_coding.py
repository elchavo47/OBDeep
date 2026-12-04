import io
import json
import secrets
import tempfile
import time
import unittest
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric import x25519

from app import Application
from coding import Coding, canonical, decode, encode, key_for, protect, public_bytes, unprotect
from envelope import seal


class CodingTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        storage = secrets.token_bytes(32)
        self.coding = Coding(storage, secrets.token_bytes(32), secrets.token_bytes(32))
        self.api = Application(str(Path(directory.name) / "db.sqlite"), self.coding)
        self.api.migrate()
        self.api.add_user("allowed", "temporary-password-001")
        self.api.add_user("other", "temporary-password-001")
        rule = {"size": 3, "offset": 1, "mask": 8, "on": 8, "off": 0, "min_mv": 12000, "max_mv": 15000}
        with self.api.connection() as db:
            db.execute("INSERT INTO vehicle_platforms VALUES(1,'Fixture','Bench','1','TEST')")
            db.execute("INSERT INTO ecu_definitions VALUES(1,1,'comfort-lighting','HW','SW')")
            db.execute("INSERT INTO coding_rules VALUES(1,1,'Bench bit',1,?)",
                       (seal(storage, canonical(rule), context=b"rule:1"),))
            db.execute("INSERT INTO coding_grants VALUES(1,1)")
        self.peer = x25519.X25519PrivateKey.generate()
        self.context = {"vin": "11111111111111111", "platform": "TEST", "hardware": "HW", "software": "SW",
                        "speed": 0, "rpm": 0, "millivolts": 12600, "current": "a5c012"}
        self.preset = {"rule": 1, "enable": True, **self.context}

    def request(self, method, path, data=None, token="", query=""):
        raw = json.dumps(data).encode() if data else b""
        env = {"PATH_INFO": "/api/v1/" + path, "REQUEST_METHOD": method, "QUERY_STRING": query,
               "wsgi.url_scheme": "https", "REMOTE_ADDR": "127.0.0.1", "CONTENT_LENGTH": str(len(raw)),
               "CONTENT_TYPE": "application/json", "HTTP_AUTHORIZATION": "Bearer " + token, "wsgi.input": io.BytesIO(raw)}
        state = {}
        response = self.api(env, lambda status, _: state.update(code=int(status.split()[0])))
        return state["code"], json.loads(b"".join(response))

    def login(self, name="allowed"):
        code, output = self.request("POST", "auth/session", data={"name": name, "password": "temporary-password-001",
                                    "device": "9c3700c4-bbf9-41bd-aeb2-b523bb51dc72"})
        self.assertEqual(code, 200)
        return output["access_token"]

    def call(self, purpose, payload, token, *, stamp=None, tampered=False):
        stamp = stamp or secrets.token_bytes(16)
        binding = purpose.encode() + b":" + stamp
        server = public_bytes(self.coding.exchange)
        box = protect(key_for(self.peer, server, stamp, "request"), {"at": int(time.time()), **payload}, binding)
        if tampered:
            bits = bytearray(decode(box))
            bits[-1] ^= 1
            box = encode(bits)
        code, response = self.request("POST", "coding/" + purpose,
                                      {"request_id": encode(stamp), "client_key": encode(public_bytes(self.peer)),
                                       "payload": box}, token)
        if code != 200:
            return code, response
        self.assertEqual(decode(response["request_id"]), stamp)
        encrypted = response["payload"]
        self.coding.signer.public_key().verify(decode(response["signature"]), binding + b":" + encrypted.encode())
        return code, unprotect(key_for(self.peer, server, stamp, "response"), encrypted, binding)

    def test_round_trip_and_replay(self):
        token = self.login()
        stamp = secrets.token_bytes(16)
        code, prepared = self.call("prepare", self.preset, token, stamp=stamp)
        self.assertEqual(code, 200)
        self.assertNotIn("target", prepared)
        self.assertEqual(self.call("prepare", self.preset, token, stamp=stamp)[0], 409)
        context = {"operation": prepared["operation"], **self.context}
        approval = {"approved": True, "sequence": 1, **context}
        self.assertEqual(self.call("authorize", {**approval, "current": "a5d012"}, token)[0], 409)
        code, authorized = self.call("authorize", approval, token)
        self.assertEqual(code, 200)
        self.assertEqual(authorized["target"], "a5c812")
        self.assertEqual(self.call("authorize", approval, token)[0], 409)
        code, result = self.call("result", {"result": "received", "sequence": 2, "observed": authorized["target"], **context}, token)
        self.assertEqual(code, 200)
        self.assertEqual(result["state"], "verified")
        with self.api.connection() as db:
            self.assertNotIn(b"a5c012", db.execute("SELECT encrypted_snapshot FROM coding_backups").fetchone()[0])

    def test_restore_requires_verified_backup_and_matching_current_value(self):
        token = self.login()
        _, first = self.call("prepare", self.preset, token)
        old = {"source_operation": first["operation"], **self.context}
        self.assertEqual(self.call("restore", old, token)[0], 404)
        context = {"operation": first["operation"], **self.context}
        _, authorized = self.call("authorize", {"approved": True, "sequence": 1, **context}, token)
        _, receipt = self.call("result", {"result": "received", "sequence": 2, "observed": authorized["target"], **context}, token)
        self.assertEqual(receipt["state"], "verified")
        self.assertEqual(self.call("restore", old, token)[0], 409)
        restored_context = {**old, "current": authorized["target"]}
        code, restored = self.call("restore", restored_context, token)
        self.assertEqual(code, 200)
        self.assertTrue(restored["restore"])
        self.assertNotIn("target", restored)
        code, redo = self.call("authorize", {**restored_context, "operation": restored["operation"], "approved": True, "sequence": 1}, token)
        self.assertEqual(code, 200)
        self.assertEqual(redo["target"], self.context["current"])

    def test_invalid_envelope_vehicle_and_grant(self):
        token = self.login()
        self.assertEqual(self.call("prepare", self.preset, token, tampered=True)[0], 400)
        self.assertEqual(self.call("prepare", {**self.preset, "speed": 1}, token)[0], 409)
        self.assertEqual(self.call("prepare", {**self.preset, "software": "other"}, token)[0], 409)
        code, prepared = self.call("prepare", self.preset, token)
        self.assertEqual(code, 200)
        approval = {**self.context, "vin": "22222222222222222", "operation": prepared["operation"], "sequence": 1, "approved": True}
        self.assertEqual(self.call("authorize", approval, token)[0], 404)
        other = self.login("other")
        self.assertEqual(self.call("prepare", self.preset, other)[0], 404)

    def test_catalog_filter_and_no_raw_export(self):
        token = self.login()
        code, result = self.request("GET", "coding/features", token=token, query="platform=TEST&hardware=HW&software=SW")
        self.assertEqual(code, 200)
        self.assertEqual(result["features"], [{"id": 1, "revision": 1, "feature": "Bench bit"}])
        self.assertEqual(self.request("GET", "vehicles/models", query="brand=fixture&q=en")[1], {"items": ["Bench"]})
        self.assertEqual(self.request("GET", "vehicles/models", query="q=en")[1], {"items": []})

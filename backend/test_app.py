import io
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.exceptions import InvalidTag

from app import Application
from envelope import open_envelope, seal


class ApplicationTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.api = Application(str(Path(directory.name) / "test.sqlite3"))
        self.api.migrate()
        self.api.add_user("driver", "a-very-long-test-password")

    def request(self, method, path, body=None, token=None, scheme="https"):
        payload = json.dumps(body).encode() if body is not None else b""
        env = {"PATH_INFO": path, "REQUEST_METHOD": method, "REMOTE_ADDR": "127.0.0.1",
               "wsgi.url_scheme": scheme, "CONTENT_LENGTH": str(len(payload)),
               "CONTENT_TYPE": "application/json", "wsgi.input": io.BytesIO(payload)}
        if token:
            env["HTTP_AUTHORIZATION"] = "Bearer " + token
        response = {}
        result = self.api(env, lambda status, headers: response.update(status=status, headers=dict(headers)))
        return int(response["status"][:3]), json.loads(b"".join(result))

    def login(self):
        code, tokens = self.request("POST", "/api/v1/auth/session", {
            "name": "driver", "password": "a-very-long-test-password",
            "device": "9c3700c4-bbf9-41bd-aeb2-b523bb51dc72"})
        self.assertEqual(code, 200)
        return tokens

    def test_status_and_https(self):
        self.assertEqual(self.request("GET", "/api/v1/status")[1]["coding"], "disabled")
        self.assertEqual(self.request("GET", "/api/v1/status", scheme="http")[0], 400)

    def test_private_catalog_and_write_route_are_closed(self):
        self.assertEqual(self.request("GET", "/api/v1/coding/features")[0], 401)
        tokens = self.login()
        self.assertEqual(self.request("GET", "/api/v1/coding/features", token=tokens["access_token"]),
                         (200, {"enabled": False, "features": []}))
        self.assertEqual(self.request("POST", "/api/v1/coding/authorize", token=tokens["access_token"])[0], 404)

    def test_refresh_rotation_and_reuse(self):
        tokens = self.login()
        body = {"refresh_token": tokens["refresh_token"]}
        code, next_tokens = self.request("POST", "/api/v1/auth/refresh", body)
        self.assertEqual(code, 200)
        self.assertEqual(self.request("GET", "/api/v1/coding/features", token=tokens["access_token"])[0], 401)
        self.assertEqual(self.request("POST", "/api/v1/auth/refresh", body)[0], 401)
        self.assertEqual(self.request("GET", "/api/v1/coding/features", token=next_tokens["access_token"])[0], 401)

    def test_logout_and_token_storage(self):
        tokens = self.login()
        with sqlite3.connect(self.api.database) as db:
            stored = db.execute("SELECT access_hash,refresh_hash FROM sessions").fetchone()
            self.assertEqual(tuple(map(len, stored)), (32, 32))
        self.assertEqual(self.request("POST", "/api/v1/auth/logout", token=tokens["access_token"])[0], 200)
        self.assertEqual(self.request("POST", "/api/v1/auth/refresh", {"refresh_token": tokens["refresh_token"]})[0], 401)

    @patch('app.time.time', return_value=1800000000)
    def test_account_rate_limit(self, _clock):
        body = {"name": "driver", "password": "wrong", "device": "9c3700c4-bbf9-41bd-aeb2-b523bb51dc72"}
        for _ in range(10):
            self.assertEqual(self.request("POST", "/api/v1/auth/session", body)[0], 401)
        self.assertEqual(self.request("POST", "/api/v1/auth/session", body)[0], 429)

    def test_envelope_binding_and_integrity(self):
        key = bytes(range(32))
        encrypted = seal(key, b"private", context=b"rule:1")
        self.assertEqual(open_envelope(key, encrypted, context=b"rule:1"), b"private")
        self.assertNotEqual(seal(key, b"private", context=b"rule:1"), encrypted)
        with self.assertRaises(InvalidTag):
            open_envelope(key, encrypted, context=b"rule:2")
        with self.assertRaises(InvalidTag):
            open_envelope(key, encrypted[:-1] + bytes([encrypted[-1] ^ 1]), context=b"rule:1")


if __name__ == "__main__":
    unittest.main()

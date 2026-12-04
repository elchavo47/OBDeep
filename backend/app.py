"""WSGI authentication and server status for OBDeep."""
import getpass
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import sys
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import parse_qs

from coding import Coding, CodingError, decode

ACCESS_TTL = 900
REFRESH_TTL = 7 * 24 * 3600
NAME = re.compile(r"[A-Za-z0-9_.@-]{3,80}")
TOKEN = re.compile(r"[A-Za-z0-9_-]{43}")
ROOT = Path(__file__).resolve().parent


def password_hash(password, salt):
    return hashlib.scrypt(password.encode(), salt=salt, n=2**15, r=8, p=1, maxmem=64 * 1024**2)


def digest(token):
    return hashlib.sha256(token.encode()).digest()


class APIError(Exception):
    def __init__(self, status, message):
        self.status = status
        self.message = message


class Application:
    def __init__(self, database, coding=None):
        self.database = database
        self.coding = coding or Coding()

    @contextmanager
    def connection(self):
        db = sqlite3.connect(self.database, timeout=8)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        try:
            with db:
                yield db
        finally:
            db.close()

    def migrate(self):
        with self.connection() as db:
            db.execute("PRAGMA journal_mode=WAL")
            for file in sorted((ROOT / "migrations").glob("*.sql")):
                db.executescript("BEGIN IMMEDIATE;\n" + file.read_text() + "\nCOMMIT;")

    def add_user(self, name, password):
        if not NAME.fullmatch(name) or not 14 <= len(password) <= 128:
            raise ValueError("Use a valid account name and a password of 14–128 characters.")
        salt = secrets.token_bytes(16)
        with self.connection() as db:
            db.execute("INSERT INTO users(name,password_hash,salt) VALUES(?,?,?)",
                       (name.lower(), password_hash(password, salt), salt))

    def limit(self, scope, maximum):
        bucket = int(time.time()) // 60
        with self.connection() as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("DELETE FROM rate_counts WHERE bucket < ?", (bucket - 2,))
            row = db.execute(
                """INSERT INTO rate_counts(scope,bucket,count) VALUES(?,?,1)
                   ON CONFLICT(scope,bucket) DO UPDATE SET count=count+1 RETURNING count""",
                (scope, bucket)).fetchone()
        if row["count"] > maximum:
            raise APIError("429 Too Many Requests", "rate_limited")

    @staticmethod
    def body(env):
        if env.get("CONTENT_TYPE", "").split(";")[0] != "application/json":
            raise APIError("415 Unsupported Media Type", "expected_json")
        try:
            size = int(env.get("CONTENT_LENGTH") or "0")
        except ValueError as error:
            raise APIError("400 Bad Request", "invalid_body") from error
        if not 0 < size <= 4096:
            raise APIError("400 Bad Request", "invalid_size")
        try:
            data = json.loads(env["wsgi.input"].read(size))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise APIError("400 Bad Request", "invalid_json") from error
        if not isinstance(data, dict):
            raise APIError("400 Bad Request", "expected_object")
        return data

    @staticmethod
    def tokens():
        access, refresh = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        return {"access_token": access, "refresh_token": refresh,
                "expires_in": ACCESS_TTL, "token_type": "Bearer"}

    @staticmethod
    def audit(db, event, subject):
        db.execute("INSERT INTO audit_logs(event,subject,timestamp) VALUES(?,?,?)",
                   (event, subject, int(time.time())))

    def login(self, data):
        name, password, device = (data.get(key) for key in ("name", "password", "device"))
        if not isinstance(name, str) or not NAME.fullmatch(name) or not isinstance(password, str) or not 1 <= len(password) <= 128:
            raise APIError("400 Bad Request", "invalid_credentials_format")
        if not isinstance(device, str) or len(device) != 36:
            raise APIError("400 Bad Request", "invalid_device")
        try:
            device = str(uuid.UUID(device))
        except ValueError as error:
            raise APIError("400 Bad Request", "invalid_device") from error
        name = name.lower()
        self.limit("user:" + name, 10)
        self.limit("device:" + device, 15)
        with self.connection() as db:
            user = db.execute("SELECT * FROM users WHERE name=?", (name,)).fetchone()
            derived = password_hash(password, user["salt"] if user else bytes(16))
            if not hmac.compare_digest(derived, user["password_hash"] if user else bytes(64)) or not user or not user["enabled"]:
                raise APIError("401 Unauthorized", "invalid_credentials")
            db.execute("BEGIN IMMEDIATE")
            db.execute("INSERT OR IGNORE INTO devices(user_id,identifier) VALUES(?,?)", (user["id"], device))
            device_id = db.execute("SELECT id FROM devices WHERE user_id=? AND identifier=?", (user["id"], device)).fetchone()["id"]
            db.execute("UPDATE sessions SET revoked=1 WHERE device_id=? AND revoked=0", (device_id,))
            tokens, now = self.tokens(), int(time.time())
            db.execute("""INSERT INTO sessions(device_id,access_hash,refresh_hash,expires_at,refresh_until)
                          VALUES(?,?,?,?,?)""", (device_id, digest(tokens["access_token"]), digest(tokens["refresh_token"]), now + ACCESS_TTL, now + REFRESH_TTL))
            self.audit(db, "login", user["id"])
        return tokens

    def refresh(self, data):
        token = data.get("refresh_token")
        if not isinstance(token, str) or not TOKEN.fullmatch(token):
            raise APIError("401 Unauthorized", "invalid_refresh")
        hashed, now = digest(token), int(time.time())
        with self.connection() as db:
            db.execute("BEGIN IMMEDIATE")
            retired = db.execute("SELECT session_id FROM retired_refresh WHERE digest=?", (hashed,)).fetchone()
            session = db.execute(
                """SELECT s.* FROM sessions s JOIN devices d ON d.id=s.device_id JOIN users u ON u.id=d.user_id
                   WHERE s.refresh_hash=? AND s.revoked=0 AND s.refresh_until>? AND u.enabled=1""", (hashed, now)).fetchone()
            if retired:
                db.execute("UPDATE sessions SET revoked=1 WHERE id=?", (retired["session_id"],))
                self.audit(db, "refresh_reuse", retired["session_id"])
            elif session:
                tokens = self.tokens()
                db.execute("INSERT INTO retired_refresh(digest,session_id) VALUES(?,?)", (hashed, session["id"]))
                db.execute("UPDATE sessions SET access_hash=?,refresh_hash=?,expires_at=? WHERE id=?",
                           (digest(tokens["access_token"]), digest(tokens["refresh_token"]), min(session["refresh_until"], now + ACCESS_TTL), session["id"]))
                self.audit(db, "refresh", session["id"])
                return tokens
        raise APIError("401 Unauthorized", "invalid_refresh")

    @staticmethod
    def authenticate(db, env):
        parts = env.get("HTTP_AUTHORIZATION", "").split()
        if len(parts) != 2 or parts[0].lower() != "bearer" or not TOKEN.fullmatch(parts[1]):
            raise APIError("401 Unauthorized", "invalid_session")
        session = db.execute(
            """SELECT s.id FROM sessions s JOIN devices d ON d.id=s.device_id JOIN users u ON u.id=d.user_id
               WHERE s.access_hash=? AND s.expires_at>? AND s.revoked=0 AND u.enabled=1""",
            (digest(parts[1]), int(time.time()))).fetchone()
        if not session:
            raise APIError("401 Unauthorized", "invalid_session")
        return session["id"]

    def dispatch(self, env):
        if env.get("wsgi.url_scheme") != "https":
            raise APIError("400 Bad Request", "https_required")
        path, method = env.get("PATH_INFO"), env.get("REQUEST_METHOD")
        if (method, path) == ("GET", "/api/v1/status"):
            with self.connection() as db:
                db.execute("SELECT id FROM sessions LIMIT 1").fetchone()
                enabled = self.coding.enabled(db)
            return {"service": "obdeep", "version": 1, "coding": "enabled" if enabled else "disabled"}
        address = env.get("REMOTE_ADDR", "")[:64]
        if method == "POST" and path == "/api/v1/auth/session":
            self.limit("login:" + address, 30)
            return self.login(self.body(env))
        if method == "POST" and path == "/api/v1/auth/refresh":
            self.limit("refresh:" + address, 60)
            return self.refresh(self.body(env))
        catalog = {"brands": "brand", "models": "model", "platforms": "platform"}
        catalog_action = path.removeprefix("/api/v1/vehicles/") if path else ""
        if method == "GET" and catalog_action in catalog:
            self.limit("catalog:" + address, 45)
            query = self.query(env)
            return self.catalog(catalog_action, catalog, query)
        actions = {("GET", "/api/v1/coding/features"), ("GET", "/api/v1/coding/keys"),
                   ("POST", "/api/v1/auth/logout"), ("POST", "/api/v1/coding/prepare"),
                   ("POST", "/api/v1/coding/authorize"), ("POST", "/api/v1/coding/result"),
                   ("POST", "/api/v1/coding/restore")}
        if (method, path) in actions:
            self.limit("private:" + address, 90)
            with self.connection() as db:
                session = self.authenticate(db, env)
            if path not in ("/api/v1/auth/logout", "/api/v1/coding/features", "/api/v1/coding/keys"):
                self.limit("coding-operation:" + str(session), 24)
            with self.connection() as db:
                db.execute("BEGIN IMMEDIATE")
                session = self.authenticate(db, env)
                if path.endswith("/logout"):
                    db.execute("UPDATE sessions SET revoked=1 WHERE id=?", (session,))
                    self.audit(db, "logout", session)
                    return {"revoked": True}
                if path.endswith("/features"):
                    return self.coding.features(db, session, self.query(env))
                if path.endswith("/keys"):
                    if not self.coding.enabled(db):
                        raise APIError("404 Not Found", "coding_unavailable")
                    return self.coding.keys()
                if not self.coding.enabled(db):
                    raise APIError("404 Not Found", "coding_unavailable")
                purpose = path.rsplit("/", 1)[1]
                output = self.coding.handle(db, session, purpose, self.body(env))
                self.audit(db, "coding_" + purpose, session)
                return output
        raise APIError("404 Not Found", "not_found")

    @staticmethod
    def query(env):
        raw = env.get("QUERY_STRING", "")
        if len(raw) > 512:
            raise APIError("400 Bad Request", "invalid_query")
        try:
            return parse_qs(raw, max_num_fields=8)
        except ValueError as error:
            raise APIError("400 Bad Request", "invalid_query") from error

    def catalog(self, action, fields, query):
        column = fields[action]
        term = query.get("q", [""])[0]
        if len(term) > 60:
            raise APIError("400 Bad Request", "invalid_query")
        filters = [("brand", query.get("brand", [""])[0]), ("model", query.get("model", [""])[0])]
        needed = filters[:{"brands": 0, "models": 1, "platforms": 2}[action]]
        if any(not value or len(value) > 80 for _, value in needed):
            return {"items": []}
        predicates = f"instr(lower({column}), lower(?)) > 0" if term else "1=1"
        predicates += "".join(" AND " + name + " = ? COLLATE NOCASE" for name, _ in needed)
        params = ([term] if term else []) + [value for _, value in needed]
        with self.connection() as db:
            rows = db.execute(f"SELECT DISTINCT {column} FROM vehicle_platforms WHERE {predicates} ORDER BY {column} LIMIT 40", params)
            return {"items": [row[0] for row in rows]}

    def __call__(self, env, start_response):
        try:
            payload, status = self.dispatch(env), "200 OK"
        except (APIError, CodingError) as error:
            payload, status = {"error": getattr(error, "message", None) or error.code}, error.status
        except sqlite3.Error:
            payload, status = {"error": "service_unavailable"}, "503 Service Unavailable"
        data = json.dumps(payload, separators=(",", ":")).encode()
        headers = [("Content-Type", "application/json; charset=utf-8"),
                   ("Content-Length", str(len(data))), ("Cache-Control", "no-store"),
                   ("X-Content-Type-Options", "nosniff"), ("Strict-Transport-Security", "max-age=31536000")]
        start_response(status, headers)
        return [data]


def optional_key(name):
    value = os.getenv(name)
    return decode(value, 32) if value else None


application = Application(
    os.getenv("OBDEEP_DATABASE", str(ROOT / "instance" / "obdeep.sqlite3")),
    Coding(*(optional_key(name) for name in ("OBDEEP_STORAGE_KEY", "OBDEEP_EXCHANGE_KEY", "OBDEEP_SIGNING_KEY"))),
)


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "migrate":
        os.umask(0o077)
        Path(application.database).parent.mkdir(parents=True, exist_ok=True)
        application.migrate()
    elif len(sys.argv) == 3 and sys.argv[1] == "add-user":
        application.add_user(sys.argv[2], getpass.getpass("Password: "))
    else:
        raise SystemExit("Usage: python app.py migrate | add-user NAME")


if __name__ == "__main__":
    main()

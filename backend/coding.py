"""One-operation envelopes and server-side coding calculation."""
import base64
import binascii
import hashlib
import hmac
import json
import re
import secrets
import time
import uuid

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ed25519, x25519
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from envelope import open_envelope, seal

LABEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._/-]{0,79}")
VIN = re.compile(r"[A-HJ-NPR-Z0-9]{17}")
HEX = re.compile(r"(?:[A-Fa-f0-9]{2}){1,128}")
SAFE_UNIT = "comfort-lighting"


class CodingError(Exception):
    def __init__(self, status, code):
        self.status, self.code = status, code


def encode(data):
    return base64.b64encode(data).decode("ascii")


def decode(data, size=None):
    if not isinstance(data, str):
        raise ValueError("invalid base64 input")
    value = base64.b64decode(data, validate=True)
    if size is not None and len(value) != size:
        raise ValueError("invalid decoded length")
    return value


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")


def key_for(private, public, salt, purpose):
    shared = private.exchange(x25519.X25519PublicKey.from_public_bytes(public))
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=salt,
                info=("obdeep/coding/v1/" + purpose).encode()).derive(shared)


def public_bytes(private):
    return private.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def protect(key, message, binding):
    nonce = secrets.token_bytes(12)
    return encode(nonce + AESGCM(key).encrypt(nonce, canonical(message), binding))


def unprotect(key, payload, binding):
    ciphertext = decode(payload)
    if not 28 <= len(ciphertext) <= 4096:
        raise ValueError("invalid envelope size")
    result = json.loads(AESGCM(key).decrypt(ciphertext[:12], ciphertext[12:], binding))
    if not isinstance(result, dict):
        raise ValueError("invalid envelope plaintext")
    return result


class Coding:
    def __init__(self, storage_key=None, exchange_key=None, signing_key=None):
        self.storage_key = storage_key
        self.exchange = x25519.X25519PrivateKey.from_private_bytes(exchange_key) if exchange_key else None
        self.signer = ed25519.Ed25519PrivateKey.from_private_bytes(signing_key) if signing_key else None

    def enabled(self, db):
        return bool(self.storage_key and self.exchange and self.signer and db.execute(
            """SELECT 1 FROM coding_rules r JOIN ecu_definitions e ON e.id=r.ecu_id
               WHERE e.unit=? LIMIT 1""", (SAFE_UNIT,)).fetchone())

    @staticmethod
    def entitled(db, session, platform):
        return db.execute(
            """SELECT 1 FROM coding_grants g JOIN devices d ON d.user_id=g.user_id
               JOIN sessions s ON s.device_id=d.id WHERE g.platform_id=? AND s.id=?""",
            (platform, session)).fetchone() is not None

    def features(self, db, session, query):
        if not self.enabled(db):
            return {"enabled": False, "features": []}
        fields = [query.get(name, [""])[0] for name in ("platform", "hardware", "software")]
        if not all(LABEL.fullmatch(item) for item in fields):
            return {"enabled": True, "features": []}
        rows = db.execute(
            """SELECT r.id, r.feature, r.revision FROM coding_rules r JOIN ecu_definitions e ON e.id=r.ecu_id
               JOIN vehicle_platforms v ON e.platform_id=v.id JOIN coding_grants g ON g.platform_id=v.id
               JOIN devices d ON d.user_id=g.user_id JOIN sessions s ON s.device_id=d.id
               WHERE v.platform=? AND e.hardware=? AND e.software=? AND e.unit=? AND s.id=?
                 AND r.revision=(SELECT max(x.revision) FROM coding_rules x WHERE x.ecu_id=r.ecu_id AND x.feature=r.feature)
               ORDER BY r.feature LIMIT 25""", (*fields, SAFE_UNIT, session)).fetchall()
        return {"enabled": True, "features": [dict(row) for row in rows]}

    def keys(self):
        return {"exchange": encode(public_bytes(self.exchange)), "signing": encode(public_bytes(self.signer))}

    def input(self, request, purpose):
        try:
            peer = decode(request.get("client_key"), 32)
            stamp = decode(request.get("request_id"), 16)
            binding = purpose.encode() + b":" + stamp
            message = unprotect(key_for(self.exchange, peer, stamp, "request"), request.get("payload"), binding)
            now = int(time.time())
            if type(message["at"]) is not int or abs(message["at"] - now) > 30:
                raise ValueError("expired request")
            return peer, stamp, message, now
        except (KeyError, ValueError, InvalidTag, binascii.Error, UnicodeError) as error:
            raise CodingError("400 Bad Request", "invalid_coding_envelope") from error

    def prepare(self, db, session, peer, stamp, message, now):
        context = self.rule(db, session, message.get("rule"))
        if not isinstance(message.get("vin"), str) or not VIN.fullmatch(message["vin"]):
            raise CodingError("400 Bad Request", "invalid_vehicle")
        if any(message.get(field) != context[field] for field in ("platform", "hardware", "software")):
            raise CodingError("409 Conflict", "vehicle_mismatch")
        self.validate_conditions(message, context["rule"])
        setting = message.get("enable")
        original = self.parse_bytes(message.get("current"))
        if type(setting) is not bool:
            raise CodingError("400 Bad Request", "invalid_setting")
        rule = context["rule"]
        offset, mask = rule["offset"], rule["mask"]
        size = rule["size"]
        if len(original) != size:
            raise CodingError("409 Conflict", "unexpected_ecu_length")
        patch = bytearray(original)
        patch[offset] = (patch[offset] & ~mask) | (rule["on"] if setting else rule["off"])
        if original == patch:
            raise CodingError("409 Conflict", "unchanged")
        return self.allocate(db, session, peer, stamp, message["vin"], context, now,
                             original, patch, {"enable": setting})

    def allocate(self, db, session, peer, stamp, vin, rule, now, original, target, metadata):
        operation = str(uuid.UUID(bytes=stamp))
        vehicle = self.vehicle_id(vin)
        expires = now + 45
        inserted = db.execute(
            """INSERT OR IGNORE INTO coding_operations(id,session_id,rule_id,created_at,expires_at,state)
               VALUES(?,?,?,?,?,'prepared')""", (operation, session, rule["id"], now, expires))
        if inserted.rowcount != 1:
            raise CodingError("409 Conflict", "request_already_used")
        db.execute("INSERT INTO coding_operation_context VALUES(?,?,?,?,0)",
                   (operation, vehicle, peer, hashlib.sha256(target).digest()))
        backup = {"original": original.hex(), "target": target.hex()}
        storage = seal(self.storage_key, canonical(backup), context=("operation:" + operation).encode())
        db.execute("INSERT INTO coding_backups VALUES(?,?)", (operation, storage))
        return {"operation": operation, "expires_at": expires, "feature": rule["feature"], **metadata}

    def restore(self, db, session, peer, stamp, message, now):
        source = message.get("source_operation")
        vin = message.get("vin")
        if not isinstance(source, str) or len(source) != 36 or not isinstance(vin, str) or not VIN.fullmatch(vin):
            raise CodingError("400 Bad Request", "invalid_restore_request")
        record = db.execute(
            """SELECT o.id,o.rule_id,c.vehicle,c.expected_hash,s.device_id
                 FROM coding_operations o JOIN coding_operation_context c ON c.operation_id=o.id
                 JOIN sessions s ON s.id=o.session_id
                 WHERE o.id=? AND o.state='verified'
                 AND s.device_id=(SELECT device_id FROM sessions WHERE id=?)""", (source, session)).fetchone()
        if not record or not hmac.compare_digest(record["vehicle"], self.vehicle_id(vin)):
            raise CodingError("404 Not Found", "backup_not_found")
        rule = self.rule(db, session, record["rule_id"])
        if any(message.get(field) != rule[field] for field in ("platform", "hardware", "software")):
            raise CodingError("409 Conflict", "vehicle_mismatch")
        self.validate_conditions(message, rule["rule"])
        current = self.parse_bytes(message.get("current"))
        if not hmac.compare_digest(record["expected_hash"], hashlib.sha256(current).digest()):
            raise CodingError("409 Conflict", "restore_value_changed")
        backup = self.backup(db, record["id"])
        return self.allocate(db, session, peer, stamp, vin, rule, now, current,
                             bytes.fromhex(backup["original"]), {"restore": True})

    def authorize(self, db, operation, message, now):
        if operation["state"] != "prepared" or message.get("approved") is not True or message.get("sequence") != 1:
            raise CodingError("409 Conflict", "authorization_already_used_or_missing")
        self.validate_conditions(message, operation["rule"])
        backup = self.backup(db, operation["id"])
        if not hmac.compare_digest(self.parse_bytes(message.get("current")), bytes.fromhex(backup["original"])):
            raise CodingError("409 Conflict", "ecu_value_changed")
        db.execute("UPDATE coding_operations SET state='authorized' WHERE id=?", (operation["id"],))
        db.execute("UPDATE coding_operation_context SET sequence=1 WHERE operation_id=?", (operation["id"],))
        return {"operation": operation["id"], "expires_at": min(now + 15, operation["expires_at"]),
                "sequence": 1, "target": backup["target"], "feature": operation["feature"]}

    def result(self, db, operation, message):
        if operation["state"] != "authorized" or message.get("sequence") != 2:
            raise CodingError("409 Conflict", "invalid_operation_state")
        result = message.get("result")
        if result not in ("received", "failed", "unknown"):
            raise CodingError("400 Bad Request", "invalid_operation_result")
        if result == "received":
            actual = self.parse_bytes(message.get("observed"))
            result = "verified" if hmac.compare_digest(hashlib.sha256(actual).digest(), operation["expected_hash"]) else "failed"
        db.execute("UPDATE coding_operations SET state=? WHERE id=?", (result, operation["id"]))
        db.execute("UPDATE coding_operation_context SET sequence=2 WHERE operation_id=?", (operation["id"],))
        return {"operation": operation["id"], "state": result}

    def operation(self, db, session, peer, message, now, purpose):
        operation_id = message.get("operation")
        if not isinstance(operation_id, str) or len(operation_id) != 36:
            raise CodingError("400 Bad Request", "invalid_operation_id")
        row = db.execute(
            """SELECT o.*, c.vehicle,c.client_key,c.expected_hash FROM coding_operations o
               JOIN coding_operation_context c ON c.operation_id=o.id WHERE o.id=? AND o.session_id=?""",
            (operation_id, session)).fetchone()
        vehicle = message.get("vin")
        if not row or not isinstance(vehicle, str) or not VIN.fullmatch(vehicle) or not hmac.compare_digest(row["vehicle"], self.vehicle_id(vehicle)) or not hmac.compare_digest(row["client_key"], peer):
            raise CodingError("404 Not Found", "operation_not_found")
        if now > row["expires_at"] + (90 if purpose == "result" else 0):
            raise CodingError("409 Conflict", "operation_expired")
        rule = self.rule(db, session, row["rule_id"])
        if any(message.get(field) != rule[field] for field in ("platform", "hardware", "software")):
            raise CodingError("409 Conflict", "vehicle_mismatch")
        return {**rule, **dict(row)}

    def handle(self, db, session, purpose, request):
        if not self.enabled(db):
            raise CodingError("404 Not Found", "coding_unavailable")
        peer, stamp, message, now = self.input(request, purpose)
        if purpose == "prepare":
            output = self.prepare(db, session, peer, stamp, message, now)
        elif purpose == "restore":
            output = self.restore(db, session, peer, stamp, message, now)
        else:
            operation = self.operation(db, session, peer, message, now, purpose)
            output = self.authorize(db, operation, message, now) if purpose == "authorize" else self.result(db, operation, message)
        binding = purpose.encode() + b":" + stamp
        box = protect(key_for(self.exchange, peer, stamp, "response"), output, binding)
        signature = self.signer.sign(binding + b":" + box.encode())
        return {"request_id": encode(stamp), "payload": box, "signature": encode(signature)}

    def vehicle_id(self, vin):
        return hmac.digest(self.storage_key, b"obdeep/vin/" + vin.encode("ascii"), "sha256").hex()

    def rule(self, db, session, rule_id):
        if type(rule_id) is not int:
            raise CodingError("404 Not Found", "rule_not_found")
        row = db.execute(
            """SELECT r.*,e.platform_id,e.unit,e.hardware,e.software,v.platform
               FROM coding_rules r JOIN ecu_definitions e ON e.id=r.ecu_id
               JOIN vehicle_platforms v ON v.id=e.platform_id WHERE r.id=? AND e.unit=?
               AND r.revision=(SELECT max(x.revision) FROM coding_rules x WHERE x.ecu_id=r.ecu_id AND x.feature=r.feature)""",
            (rule_id, SAFE_UNIT)).fetchone()
        if not row or not self.entitled(db, session, row["platform_id"]):
            raise CodingError("404 Not Found", "rule_not_found")
        rule = json.loads(open_envelope(self.storage_key, row["rule_envelope"],
                                        context=("rule:" + str(row["id"])).encode()))
        if not self.valid_rule(rule):
            raise CodingError("503 Service Unavailable", "invalid_rule_configuration")
        return {**dict(row), "rule": rule}

    @staticmethod
    def valid_rule(rule):
        fields = ("size", "offset", "mask", "on", "off", "min_mv", "max_mv")
        return isinstance(rule, dict) and all(type(rule.get(field)) is int for field in fields) and (
            0 <= rule["offset"] < rule["size"] <= 128 and 1 <= rule["mask"] <= 255 and
            all(0 <= rule[field] <= rule["mask"] and rule[field] & ~rule["mask"] == 0 for field in ("on", "off")) and
            rule["on"] != rule["off"] and 11000 <= rule["min_mv"] <= rule["max_mv"] <= 15500)

    @staticmethod
    def validate_conditions(message, rule):
        mv = message.get("millivolts")
        if (type(mv) is not int or not rule["min_mv"] <= mv <= rule["max_mv"] or
                type(message.get("speed")) is not int or message["speed"] != 0 or
                type(message.get("rpm")) is not int or message["rpm"] != 0):
            raise CodingError("409 Conflict", "preconditions_failed")

    @staticmethod
    def parse_bytes(value):
        if not isinstance(value, str) or not HEX.fullmatch(value):
            raise CodingError("400 Bad Request", "invalid_ecu_value")
        return bytes.fromhex(value)

    def backup(self, db, operation):
        row = db.execute("SELECT encrypted_snapshot FROM coding_backups WHERE operation_id=?", (operation,)).fetchone()
        return json.loads(open_envelope(self.storage_key, row["encrypted_snapshot"],
                                        context=("operation:" + operation).encode()))

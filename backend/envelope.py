"""Server-side format for encrypting a single stored rule or snapshot."""
from secrets import token_bytes

from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def seal(key: bytes, data: bytes, *, context: bytes) -> bytes:
    if len(key) != 32 or not context:
        raise ValueError("A 32-byte key and a record-specific context are required")
    nonce = token_bytes(12)
    return b"\x01" + nonce + AESGCM(key).encrypt(nonce, data, b"OBDeep/storage/v1:" + context)


def open_envelope(key: bytes, blob: bytes, *, context: bytes) -> bytes:
    if len(key) != 32 or not context or len(blob) < 29 or blob[0] != 1:
        raise ValueError("Invalid storage envelope")
    return AESGCM(key).decrypt(blob[1:13], blob[13:], b"OBDeep/storage/v1:" + context)

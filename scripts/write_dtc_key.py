#!/usr/bin/env python3
"""Write the DTC pack key into iOS/App/DTCPackKey.swift at build time (CI only; never commit the result).

Reads OBDEEP_DTC_KEY (64 hex characters) and stores it as two XOR halves, so the key never sits in the binary as one
readable byte run. Without the variable the file keeps its empty arrays and the app runs without the pack.

    OBDEEP_DTC_KEY=... python3 scripts/write_dtc_key.py
"""
import os
import re
import sys

PATH = os.path.join(os.path.dirname(__file__), "..", "iOS", "App", "DTCPackKey.swift")


def array(values):
    return "[" + ", ".join(f"0x{v:02X}" for v in values) + "]"


def main():
    key_hex = os.environ.get("OBDEEP_DTC_KEY", "")
    if not key_hex:
        print("OBDEEP_DTC_KEY not set; DTC pack stays disabled in this build")
        return
    if not re.fullmatch(r"[0-9a-fA-F]{64}", key_hex):
        sys.exit("OBDEEP_DTC_KEY must be 64 hex characters")
    key = bytes.fromhex(key_hex)
    mask = os.urandom(len(key))
    other = bytes(k ^ m for k, m in zip(key, mask))
    with open(PATH, encoding="utf-8") as f:
        source = f.read()
    source, n1 = re.subn(r"static let a: \[UInt8\] = \[[^\]]*\]", "static let a: [UInt8] = " + array(mask), source)
    source, n2 = re.subn(r"static let b: \[UInt8\] = \[[^\]]*\]", "static let b: [UInt8] = " + array(other), source)
    if n1 != 1 or n2 != 1:
        sys.exit("DTCPackKey.swift does not have the expected a/b arrays")
    with open(PATH, "w", encoding="utf-8") as f:
        f.write(source)
    print("DTC pack key written")


if __name__ == "__main__":
    main()

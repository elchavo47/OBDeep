#!/usr/bin/env python3
"""Build the encrypted offline DTC description pack (iOS/App/DTCPack.bin).

Input: a folder of JSON lists [{"code": "...", "description": "..."}], one file per make or ECU family. The file name
is "<prefix>_<SET>.json" for English, or "<prefix>_<SET>_db.<lang>" for another language (tr, de, ru).
The source files are never committed (the repository is public); only the encrypted pack is.

Pack layout before encryption:
    uint32 big-endian index length | index JSON | chunks
Each chunk is raw DEFLATE of a JSON object {code: description} for one set and language; the index maps every set
and language to [offset, length] inside the chunk area and maps vehicle brands to the sets to consult.

Encryption: AES-256-GCM, 12-byte random nonce, associated data b"obdeep-dtc-v1". The file is nonce | ciphertext |
tag (the "combined" form CryptoKit opens). The key comes from OBDEEP_DTC_KEY (64 hex characters) and must be the
same one scripts/write_dtc_key.py puts into the app at build time.

    OBDEEP_DTC_KEY=... python3 scripts/build_dtc_pack.py --src /path/to/dtc --out iOS/App/DTCPack.bin
"""
import argparse
import json
import os
import re
import struct
import sys
import zlib

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

AAD = b"obdeep-dtc-v1"

# Source set name -> pack set id (ASCII ids only).
RENAME = {
    "ВАЗ_Bosch_M7_9_7": "LADA_BOSCH_M797",
    "ВАЗ_Январь_5": "LADA_JANUARY_5",
    "УАЗ_Bosch_ME17_9_71": "UAZ_BOSCH_ME17971",
}

# Vehicle brand (lower case, as typed in the vehicle profile or from the catalogue) -> sets, most specific first.
BRANDS = {
    "VAG": ["volkswagen", "vw", "audi", "seat", "cupra", "skoda", "škoda", "bentley"],
    "Porsche": ["porsche"],
    "Lambo": ["lamborghini"],
    "BMW": ["bmw", "mini", "rolls-royce"],
    "Mercedes_Benz": ["mercedes", "mercedes-benz", "smart", "maybach"],
    "Ford": ["ford"],
    "Lincoln": ["lincoln"],
    "Mercury": ["mercury"],
    "GM": ["chevrolet", "opel", "vauxhall", "buick", "cadillac", "gmc", "pontiac", "saturn", "holden", "daewoo", "hummer"],
    "Oldsmobile": ["oldsmobile"],
    "Chrysler": ["chrysler", "dodge", "jeep", "ram"],
    "Plymouth": ["plymouth"],
    "Fiat": ["fiat", "abarth", "lancia"],
    "AlfaRomeo": ["alfa romeo", "alfa"],
    "Honda": ["honda", "acura"],
    "Hyundai_Kia": ["hyundai", "kia", "genesis"],
    "JaguarLandRover": ["jaguar", "land rover", "range rover", "landrover"],
    "Mazda": ["mazda"],
    "Mitsubishi": ["mitsubishi"],
    "Nissan": ["nissan", "infiniti", "datsun"],
    "Peugeot_Citroen": ["peugeot", "citroen", "citroën", "ds"],
    "Proton": ["proton"],
    "Renault": ["renault", "dacia"],
    "Saab": ["saab"],
    "Subaru": ["subaru"],
    "Suzuki": ["suzuki"],
    "TOYOTA": ["toyota", "lexus"],
    "Volvo": ["volvo"],
    "isuzu": ["isuzu"],
    "Changan": ["changan"],
    "chery_cvt25": ["chery"],
    "havalh5gen2": ["haval", "great wall", "gwm"],
    "havalh5bcm": ["haval", "great wall", "gwm"],
    "havalh5_4G63T": ["haval", "great wall", "gwm"],
    "havalh54wd": ["haval", "great wall", "gwm"],
    "havalh5tod": ["haval", "great wall", "gwm"],
    "ladavestangpp": ["lada", "vaz"],
    "LADA_BOSCH_M797": ["lada", "vaz"],
    "LADA_JANUARY_5": ["lada", "vaz"],
    "UAZ_BOSCH_ME17971": ["uaz"],
}
GENERIC = ["OBDII"]
# Engine ECU families fitted to several makes: consulted after the make and the generic set.
FALLBACK = ["Continental_Synerject_Easy_U", "delphimt05"]

NAME = re.compile(r"^[^_]+_(?P<set>.+?)(?:_db\.(?P<lang>[a-z]{2}))?(?:\.json)?$")
LATIN = str.maketrans({"С": "C", "Р": "P", "В": "B", "О": "O"})


def load(path):
    with open(path, encoding="utf-8-sig") as f:
        rows = json.load(f)
    out = {}
    for row in rows if isinstance(rows, list) else []:
        if not isinstance(row, dict):
            continue
        code = str(row.get("code", "")).strip().strip('"').translate(LATIN).upper()
        text = re.sub(r"\s+", " ", str(row.get("description", ""))).strip()
        if not re.fullmatch(r"[0-9A-Z]{3,8}", code) or not text:
            continue
        out.setdefault(code, text)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    key_hex = os.environ.get("OBDEEP_DTC_KEY", "")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", key_hex):
        sys.exit("OBDEEP_DTC_KEY must be 64 hex characters")

    sets = {}
    for name in sorted(os.listdir(args.src)):
        m = NAME.match(name)
        if not m:
            continue
        set_id = RENAME.get(m.group("set"), m.group("set"))
        lang = m.group("lang") or "en"
        table = load(os.path.join(args.src, name))
        if table:
            sets.setdefault(set_id, {})[lang] = table

    chunks = bytearray()
    index_sets = {}
    for set_id in sorted(sets):
        for lang in sorted(sets[set_id]):
            body = json.dumps(sets[set_id][lang], ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()
            packer = zlib.compressobj(9, zlib.DEFLATED, -15)
            blob = packer.compress(body) + packer.flush()
            index_sets.setdefault(set_id, {})[lang] = [len(chunks), len(blob)]
            chunks += blob

    brands = {}
    for set_id, names in BRANDS.items():
        if set_id not in sets:
            continue
        for brand in names:
            brands.setdefault(brand, []).append(set_id)
    index = {
        "v": 1,
        "brands": brands,
        "generic": [s for s in GENERIC if s in sets],
        "fallback": [s for s in FALLBACK if s in sets],
        "sets": index_sets,
    }
    head = json.dumps(index, ensure_ascii=False, separators=(",", ":")).encode()
    plain = struct.pack(">I", len(head)) + head + bytes(chunks)
    nonce = os.urandom(12)
    sealed = nonce + AESGCM(bytes.fromhex(key_hex)).encrypt(nonce, plain, AAD)
    with open(args.out, "wb") as f:
        f.write(sealed)

    total = sum(len(t) for langs in sets.values() for t in langs.values())
    unmapped = sorted(s for s in sets if s not in BRANDS and s not in GENERIC and s not in FALLBACK)
    print(f"{len(sets)} sets, {total} descriptions, {len(sealed)} bytes -> {args.out}")
    if unmapped:
        print("sets with no brand mapping:", ", ".join(unmapped))


if __name__ == "__main__":
    main()

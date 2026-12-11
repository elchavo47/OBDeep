#!/usr/bin/env python3
"""Emit the runtime __TEXT,__text fingerprint for the just-built iOS executable.

Xcode runs this as a post-build script. The manifest is intentionally generated from the
linked binary rather than checked into the repository, so a source-only replacement cannot
silently update the expected runtime fingerprint.
"""
import hashlib
import json
import os
import re
import subprocess
import sys


def field(block: str, name: str) -> int:
    match = re.search(rf"^\s*{name}\s+(0x[0-9a-fA-F]+|[0-9]+)\s*$", block, re.MULTILINE)
    if not match:
        raise RuntimeError(f"otool output has no {name} for __text")
    return int(match.group(1), 0)


def main() -> int:
    binary = os.environ.get("TARGET_BUILD_DIR", "") + "/" + os.environ.get("EXECUTABLE_PATH", "")
    resources = os.environ.get("TARGET_BUILD_DIR", "") + "/" + os.environ.get("UNLOCALIZED_RESOURCES_FOLDER_PATH", "")
    if not os.path.isfile(binary) or not resources:
        raise RuntimeError("Xcode build paths are unavailable")
    listing = subprocess.check_output(["otool", "-l", binary], text=True)
    sections = re.split(r"\n\s*Section\n", listing)
    text_block = next((block for block in sections if re.search(r"sectname __text\b", block)), None)
    if text_block is None:
        raise RuntimeError("Mach-O __TEXT,__text section not found")
    offset = field(text_block, "offset")
    size = field(text_block, "size")
    with open(binary, "rb") as handle:
        handle.seek(offset)
        text = handle.read(size)
    if len(text) != size:
        raise RuntimeError("Could not read the complete __text section")
    os.makedirs(resources, exist_ok=True)
    manifest = {"algorithm": "sha256", "section": "__TEXT,__text", "size": size,
                "sha256": hashlib.sha256(text).hexdigest()}
    with open(os.path.join(resources, "IntegrityManifest.json"), "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"integrity manifest: {error}", file=sys.stderr)
        raise

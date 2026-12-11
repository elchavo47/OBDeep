#!/usr/bin/env python3
"""Emit runtime fingerprints and the expected Mach-O image manifest.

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


def macho_metadata(path: str):
    """Return the stable identity and __TEXT,__text fingerprint for one Mach-O file.

    The UUID and text hash are deliberately used instead of a whole-file hash: code signing,
    provisioning and Sideloadly re-signing can change the rest of the file without changing the
    code that this build actually shipped.
    """
    try:
        listing = subprocess.check_output(["otool", "-l", path], text=True, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.CalledProcessError):
        return None
    sections = re.split(r"\n\s*Section\n", listing)
    text_block = next((block for block in sections if re.search(r"sectname __text\b", block)), None)
    if text_block is None:
        return None
    try:
        offset = field(text_block, "offset")
        size = field(text_block, "size")
    except RuntimeError:
        return None
    with open(path, "rb") as handle:
        handle.seek(offset)
        text = handle.read(size)
    if len(text) != size:
        return None
    uuid_match = re.search(r"^\s*uuid\s+([0-9a-fA-F]{32})\s*$", listing, re.MULTILINE)
    return {
        "uuid": uuid_match.group(1).lower() if uuid_match else "",
        "text_sha256": hashlib.sha256(text).hexdigest(),
        "text_size": size,
    }


def is_macho(path: str) -> bool:
    try:
        description = subprocess.check_output(["file", "-b", path], text=True, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.CalledProcessError):
        return False
    return "Mach-O" in description


def image_manifest(app_bundle: str, main_binary: str):
    """Build the allowlist from the exact files Xcode copied into the app bundle."""
    candidates = []
    for root, _, names in os.walk(app_bundle):
        for name in names:
            path = os.path.join(root, name)
            if os.path.isfile(path) and is_macho(path):
                candidates.append(os.path.realpath(path))
    main_binary = os.path.realpath(main_binary)
    if main_binary not in candidates and os.path.isfile(main_binary) and is_macho(main_binary):
        candidates.append(main_binary)

    entries = []
    seen = set()
    for path in sorted(set(candidates)):
        metadata = macho_metadata(path)
        if metadata is None:
            continue
        relative = os.path.relpath(path, app_bundle).replace(os.sep, "/")
        if relative in seen:
            continue
        seen.add(relative)
        entries.append({"path": relative, **metadata})
    entries.sort(key=lambda item: (item["path"] != os.path.basename(main_binary), item["path"]))
    return entries


def main() -> int:
    binary = os.environ.get("TARGET_BUILD_DIR", "") + "/" + os.environ.get("EXECUTABLE_PATH", "")
    resources = os.environ.get("TARGET_BUILD_DIR", "") + "/" + os.environ.get("UNLOCALIZED_RESOURCES_FOLDER_PATH", "")
    if not os.path.isfile(binary) or not resources:
        raise RuntimeError("Xcode build paths are unavailable")
    metadata = macho_metadata(binary)
    if metadata is None:
        raise RuntimeError("Mach-O __TEXT,__text section not found")
    os.makedirs(resources, exist_ok=True)
    images = image_manifest(resources, binary)
    main_relative = os.path.basename(os.path.realpath(binary))
    if not any(item["path"] == main_relative for item in images):
        raise RuntimeError("main executable is missing from expected image manifest")
    manifest = {"algorithm": "sha256", "section": "__TEXT,__text", "size": metadata["text_size"],
                "sha256": metadata["text_sha256"], "images": images}
    with open(os.path.join(resources, "IntegrityManifest.json"), "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"integrity manifest: {error}", file=sys.stderr)
        raise

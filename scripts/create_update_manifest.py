#!/usr/bin/env python3
"""Produce the exact bytes signed by the release workflow."""
import argparse
import hashlib
import json
from pathlib import Path
import re

def artifact(path: Path) -> dict:
    if not path.is_file() or path.stat().st_size <= 0:
        raise ValueError(f"Missing or empty release asset: {path.name}")
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"name": path.name, "sha256": digest, "size": path.stat().st_size}

def create_manifest(version: str, build: int, directory: Path) -> bytes:
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version):
        raise ValueError("Expected a canonical major.minor.patch version")
    if build < 1:
        raise ValueError("Expected a positive build number")
    manifest = {
        "schema": 1, "version": version, "build": build,
        "assets": {
            "windows": artifact(directory / f"NexVPN-Setup-{version}.exe"),
            "android": artifact(directory / f"NexVPN-{version}-android.apk"),
        },
    }
    return json.dumps(manifest, sort_keys=True, separators=(",", ":")).encode("utf-8")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("version")
    parser.add_argument("build", type=int)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    (args.directory / "nexvpn-update.json").write_bytes(
        create_manifest(args.version, args.build, args.directory))

if __name__ == "__main__":
    main()

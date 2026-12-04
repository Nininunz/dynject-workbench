#!/usr/bin/env python3
"""Build the static example catalog from versioned .dwtweak files."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "catalog"
PACKAGES = CATALOG / "packages"
BASE_URL = "https://nininunz.github.io/dynject/packages/"


def entry(path: Path) -> dict:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected a regular package: {path}")
    with zipfile.ZipFile(path) as archive:
        manifests = [item for item in archive.infolist()
                     if re.fullmatch(r"[^/]+/[^/]+\.workbench\.plist", item.filename)]
        if len(manifests) != 1 or manifests[0].file_size > 1_000_000:
            raise ValueError(f"expected one bounded package manifest: {path}")
        # macOS's plist parser accepts comments that Python's strict XML parser rejects ("--" inside one), and it is
        # the parser dw uses: let it normalise the manifest first.
        normalised = subprocess.run(["plutil", "-convert", "binary1", "-o", "-", "-"], input=archive.read(manifests[0]),
                                    capture_output=True)
        if normalised.returncode:
            raise ValueError(f"unreadable manifest in {path}: {normalised.stderr.decode().strip()}")
        manifest = plistlib.loads(normalised.stdout)
    identifier = manifest["identifier"]
    version = manifest["version"]
    if not isinstance(identifier, str) or not isinstance(version, str):
        raise ValueError(f"invalid package identity: {path}")
    if path.name != f"{identifier}-{version}.dwtweak":
        raise ValueError(f"filename does not match package identity: {path}")
    return {
        "identifier": identifier,
        "name": manifest["name"],
        "summary": manifest.get("summary", ""),
        "version": version,
        "url": BASE_URL + path.name,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "size": path.stat().st_size,
    }


def main() -> None:
    packages = sorted(PACKAGES.glob("*.dwtweak"))
    if not packages:
        raise ValueError("catalog has no packages")
    entries = [entry(path) for path in packages]
    entries.sort(key=lambda item: (item["identifier"], item["version"]))
    index = {"formatVersion": 1, "name": "dynject workbench examples", "packages": entries}
    output = json.dumps(index, ensure_ascii=False, indent=2).encode("utf-8") + b"\n"
    if len(output) > 1_048_576:
        raise ValueError("index exceeds the 1 MiB limit")
    temporary = CATALOG / "index.json.tmp"
    temporary.write_bytes(output)
    os.replace(temporary, CATALOG / "index.json")
    print(f"indexed {len(entries)} package(s) in {CATALOG / 'index.json'}")


if __name__ == "__main__":
    main()

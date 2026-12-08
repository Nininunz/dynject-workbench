#!/usr/bin/env python3
"""Build a static catalog's index.json from the versioned .dwtweak files in its packages/ folder.

Without arguments it builds this repository's example catalog. For any other repository:

    build-index.py --catalog DIR --base-url https://you.github.io/your-repo/ --name "your tweaks"

DIR holds packages/ and gets index.json; the base URL is where DIR is served.
"""

import argparse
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
BASE_URL = "https://nininunz.github.io/dynject/packages/"


def entry(path: Path, base_url: str) -> dict:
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
        "url": base_url + path.name,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "size": path.stat().st_size,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--catalog", type=Path, default=CATALOG)
    parser.add_argument("--base-url", help="https address the catalog folder is served at")
    parser.add_argument("--name", default="dynject workbench examples")
    options = parser.parse_args()
    catalog = options.catalog.resolve()
    if catalog != CATALOG and not options.base_url:
        parser.error("--catalog needs --base-url")
    base_url = BASE_URL
    if options.base_url:
        if not re.fullmatch(r"https://[^\s?#@]+", options.base_url):
            parser.error("--base-url is an https address without a query or fragment")
        base_url = options.base_url.rstrip("/") + "/packages/"
    if not options.name or len(options.name.encode()) > 120:
        parser.error("--name is 1 to 120 bytes")
    packages = sorted((catalog / "packages").glob("*.dwtweak"))
    if not packages:
        raise ValueError("catalog has no packages")
    entries = [entry(path, base_url) for path in packages]
    entries.sort(key=lambda item: (item["identifier"], item["version"]))
    index = {"formatVersion": 1, "name": options.name, "packages": entries}
    output = json.dumps(index, ensure_ascii=False, indent=2).encode("utf-8") + b"\n"
    if len(output) > 1_048_576:
        raise ValueError("index exceeds the 1 MiB limit")
    temporary = catalog / "index.json.tmp"
    temporary.write_bytes(output)
    os.replace(temporary, catalog / "index.json")
    print(f"indexed {len(entries)} package(s) in {catalog / 'index.json'}")


if __name__ == "__main__":
    main()

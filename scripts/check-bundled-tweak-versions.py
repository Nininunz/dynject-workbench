#!/usr/bin/env python3
"""Require a bundled tweak version bump for shipped changes since the last Workbench release."""

import pathlib
import re
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parent.parent
SEMVER = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?\Z")


def git(*args, check=True):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, check=check)


def version_key(value):
    match = SEMVER.fullmatch(value)
    if not match:
        raise ValueError(f"invalid semantic version {value!r}")
    core = tuple(int(match.group(i)) for i in (1, 2, 3))
    prerelease = match.group(4)
    if prerelease is None:
        return core, (1,)
    identifiers = prerelease.split(".")
    if any(not part or (part.isdigit() and len(part) > 1 and part[0] == "0") for part in identifiers):
        raise ValueError(f"invalid semantic version {value!r}")
    return core, (0, tuple((0, int(part)) if part.isdigit() else (1, part) for part in identifiers))


def version(data, path):
    # macOS's plist parser accepts existing comments that Python's strict XML parser rejects.
    result = subprocess.run(["plutil", "-extract", "version", "raw", "-"], input=data, capture_output=True)
    if result.returncode:
        raise ValueError(f"{path}: missing or invalid version ({result.stderr.decode().strip()})")
    value = result.stdout.decode().strip()
    version_key(value)
    return value


def shipped(path):
    parts = pathlib.PurePosixPath(path).parts
    if len(parts) < 3 or parts[0] not in ("Tweaks", "Examples"):
        return None
    relative = parts[2:]
    if relative[0] in ("testhost", "demo") or relative[0].lower().startswith("testhost"):
        return None
    if relative[0] in ("README.md", ".gitignore") or path.endswith(".md"):
        return None
    return parts[0], parts[1]


def main():
    if len(sys.argv) > 2:
        raise ValueError("usage: check-bundled-tweak-versions.py [base-ref]")
    base = sys.argv[1] if len(sys.argv) == 2 else git("describe", "--tags", "--match", "v[0-9]*", "--abbrev=0", "HEAD").stdout.decode().strip()
    if not base:
        raise ValueError("no Workbench release tag found; pass a base ref")
    changes = git("diff", "--name-only", "-z", base, "--", "Tweaks", "Examples").stdout.decode().split("\0")
    bundles = sorted({bundle for path in changes if (bundle := shipped(path))})
    failures = []
    for group, name in bundles:
        manifest = f"{group}/{name}/{name}.workbench.plist"
        path = ROOT / manifest
        if not path.parent.is_dir():  # A removed tweak needs no new version.
            continue
        if not path.is_file():
            failures.append(f"{name}: shipped files changed, but {manifest} is missing")
            continue
        current = version(path.read_bytes(), manifest)
        previous = git("show", f"{base}:{manifest}", check=False)
        if previous.returncode:
            print(f"OK: new {name} {current}")
            continue
        old = version(previous.stdout, f"{base}:{manifest}")
        if version_key(current) <= version_key(old):
            failures.append(f"{name}: shipped files changed since {base}; bump {manifest} above {old} (currently {current})")
        else:
            print(f"OK: {name} {old} -> {current}")
    for failure in failures:
        print(f"ERROR: {failure}", file=sys.stderr)
    if failures:
        return 1
    if not bundles:
        print(f"OK: no bundled tweak changes since {base}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(2)

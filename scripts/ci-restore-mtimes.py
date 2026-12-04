#!/usr/bin/env python3
"""Give tracked files and their folders stable modification times, so a restored build cache stays valid.

A fresh checkout stamps every file and folder with the current time, and SwiftPM and the tweak build scripts
decide what to rebuild from those times. Each tracked file gets the time of the last commit that touched it;
each folder gets the newest time among the files below it."""
import os, subprocess
out = subprocess.run(["git", "log", "--format=%x00%ct", "--name-only", "--no-renames"],
                     capture_output=True, text=True, check=True).stdout
tracked = set(subprocess.run(["git", "ls-files", "-z"], capture_output=True, text=True, check=True).stdout.split("\0"))
seen, folders, when = set(), {}, 0
for line in out.splitlines():
    if line.startswith("\0"):
        when = int(line[1:])
    elif line in tracked and line not in seen:
        seen.add(line)
        if os.path.isfile(line) and not os.path.islink(line):
            os.utime(line, (when, when))
        folder = os.path.dirname(line)
        while True:
            folders[folder] = max(folders.get(folder, 0), when)
            if not folder: break
            folder = os.path.dirname(folder)
for folder, newest in folders.items():
    os.utime(folder or ".", (newest, newest))
print(f"restored {len(seen)} files and {len(folders)} folders")

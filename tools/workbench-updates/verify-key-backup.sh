#!/bin/sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
BACKUP=${1:-"$HOME/Documents/dynject-workbench-update-key-v1.dwkey"}
swift "$HERE/key-backup.swift" verify "$BACKUP" "$HERE/public.key"

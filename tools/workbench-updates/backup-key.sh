#!/bin/sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
DESTINATION=${1:-"$HOME/Documents/dynject-workbench-update-key-v1.dwkey"}
swift "$HERE/key-backup.swift" backup "$DESTINATION" "$HERE/public.key"
echo 'Keep the passphrase separately and copy the encrypted backup off this Mac before publishing.'

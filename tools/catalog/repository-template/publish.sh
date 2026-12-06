#!/bin/bash
# Add packages to this repository, rebuild its index and sign it. Nothing is uploaded: commit and push afterwards.
#
#   ./publish.sh --key <private-key-file> [package.dwtweak ...]
#
# without packages it rebuilds and signs what is in packages/ (do that before the signature runs out).
# DYNJECT_REPO_KEY can name the key file instead of --key. --days N sets how long the signature is good (180).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
. "$here/repository.conf"
key=${DYNJECT_REPO_KEY:-} days=180
packages=()
while [ $# -gt 0 ]; do
    case "$1" in
        --key) [ $# -ge 2 ] || { echo '--key needs a file' >&2; exit 2; }; key=$2; shift 2 ;;
        --days) [ $# -ge 2 ] || { echo '--days needs a number' >&2; exit 2; }; days=$2; shift 2 ;;
        -*) echo 'usage: ./publish.sh --key <private-key-file> [--days N] [package.dwtweak ...]' >&2; exit 2 ;;
        *) packages+=("$1"); shift ;;
    esac
done
[ -n "$key" ] || { echo 'name your private key file: --key FILE (make one with: swift tools/sign-index.swift --generate-key FILE)' >&2; exit 2; }
[ -f "$key" ] || { echo "no key file at $key" >&2; exit 1; }
case "$(cd "$(dirname "$key")" && pwd -P)/" in
    "$(cd "$here" && pwd -P)/"*) echo 'keep the private key outside this folder: everything in it gets published' >&2; exit 1 ;;
esac

for package in ${packages[@]+"${packages[@]}"}; do
    [ -f "$package" ] || { echo "no such package: $package" >&2; exit 1; }
    case "$package" in *.dwtweak) ;; *) echo "not a .dwtweak file: $package" >&2; exit 1 ;; esac
    dest="$here/packages/$(basename "$package")"
    if [ -e "$dest" ]; then
        # a published version never changes: clients that saw it would refuse the new bytes. raise the version.
        cmp -s "$package" "$dest" || { echo "refusing to replace a published package: $dest (raise the tweak's version instead)" >&2; exit 1; }
    else
        cp "$package" "$dest"
    fi
done

python3 "$here/tools/build-index.py" --catalog "$here" --base-url "$url" --name "$name"
swift "$here/tools/sign-index.swift" --index "$here/index.json" --key "$key" --days "$days"
public=$(swift "$here/tools/sign-index.swift" --public --key "$key")
swift "$here/tools/sign-index.swift" --index "$here/index.json" --verify --public-key "$public"
if command -v dw > /dev/null; then dw repo inspect "$here/index.json" > /dev/null && echo 'dw reads the index'; fi
echo "ready to commit and push. users add: ${url}index.json  with the key: $public"

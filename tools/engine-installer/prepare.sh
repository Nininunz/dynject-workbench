#!/bin/bash
# Build a reviewable host helper without installing it or touching the engine.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
[ -z "$(git -C "$root" status --porcelain)" ] || { echo 'clean committed checkout required' >&2; exit 1; }
commit=$(git -C "$root" rev-parse --short=12 HEAD)
out="$root/build/engine-installer/$commit"
mkdir -p "$out"
cache="$root/build/engine-installer/.swift-cache"
mkdir -p "$cache"
export CLANG_MODULE_CACHE_PATH="$cache" SWIFT_MODULE_CACHE_PATH="$cache"
swift build --package-path "$root" --disable-sandbox --configuration release --product DynjectEngineInstall
cp "$root/.build/release/DynjectEngineInstall" "$out/DynjectEngineInstall"
codesign --verify --strict "$out/DynjectEngineInstall"
digest=$(shasum -a 256 "$out/DynjectEngineInstall" | cut -d ' ' -f 1)
printf 'source commit: %s\nhelper: %s\nSHA-256: %s\n' "$commit" "$out/DynjectEngineInstall" "$digest"
echo 'review the helper and exact hash before any separate administrator bootstrap'

#!/bin/bash
# Build a signed candidate and test rollback + install in the disposable Dynject Test VM.
set -euo pipefail
[ "$#" -le 1 ] || { echo 'usage: test.sh [--interactive-auth]' >&2; exit 2; }
case "${1:-}" in ''|--interactive-auth) ;; *) echo 'usage: test.sh [--interactive-auth]' >&2; exit 2 ;; esac
here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../../.." && pwd)
engine=$(cd "$workbench/../dynject-fork" && pwd)
[ -z "$(git -C "$workbench" status --porcelain)" ] || { echo 'clean Workbench checkout required' >&2; exit 1; }
[ -z "$(git -C "$engine" status --porcelain)" ] || { echo 'clean engine checkout required' >&2; exit 1; }
work=$(mktemp -d /private/tmp/dynject-engine-installer-vm.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/package/assets" "$work/clang" "$work/swift"
export CLANG_MODULE_CACHE_PATH="$work/clang" SWIFT_MODULE_CACHE_PATH="$work/swift"
# DYNJECT_ENGINE_ASSETS: a folder holding an already signed release (manifest, signature, archive) to test
# with, so nothing new is signed with the release key.
if [ -n "${DYNJECT_ENGINE_ASSETS:-}" ]; then
  mkdir "$work/built-assets"
  cp "$DYNJECT_ENGINE_ASSETS"/dynject-engine.json "$DYNJECT_ENGINE_ASSETS"/dynject-engine.json.sig \
     "$DYNJECT_ENGINE_ASSETS"/dynject-engine-*.zip "$work/built-assets/"
else
  "$engine/tools/release/build.sh" --version 0.1.0-alpha.1 --min-workbench 0.1.17 \
      --keychain --out "$work/built-assets"
fi
swift build --package-path "$workbench" --disable-sandbox --product DynjectEngineInstallVM
swift build --package-path "$workbench" --disable-sandbox --configuration release --product DynjectEngineInstall
swift build --package-path "$workbench" --disable-sandbox --product dw
cp "$here/run.sh" "$here/deploy.sh" "$workbench/tools/engine-installer/bootstrap-host.sh" "$work/package/"
cp "$workbench/.build/debug/DynjectEngineInstallVM" "$workbench/.build/debug/dw" "$work/package/"
cp "$workbench/.build/release/DynjectEngineInstall" "$work/package/"
cp "$work/built-assets"/* "$work/package/assets/"
if [ "${1:-}" = --interactive-auth ]; then touch "$work/package/interactive-auth"; fi
"$work/package/DynjectEngineInstall" --version > "$work/package/installer-version.txt"
(cd "$work/package" && shasum -a 256 DynjectEngineInstallVM | cut -d ' ' -f 1 > helper-vm.sha256 &&
  shasum -a 256 DynjectEngineInstall | cut -d ' ' -f 1 > helper-host.sha256 &&
  shasum -a 256 run.sh deploy.sh bootstrap-host.sh helper-vm.sha256 helper-host.sha256 installer-version.txt DynjectEngineInstallVM DynjectEngineInstall dw assets/* > SHA256SUMS &&
  if [ -f interactive-auth ]; then shasum -a 256 interactive-auth >> SHA256SUMS; fi &&
  shasum -a 256 -s -c SHA256SUMS)
"$engine/tools/vm/run.sh" "$work/package"

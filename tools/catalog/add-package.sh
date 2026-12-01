#!/bin/bash
# Build one owned tweak and add its new version to the public example catalog.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../.." && pwd)
source_dir=$(cd "${1:?usage: add-package.sh tweak-folder}" && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

"$source_dir/build.sh"
swift build --package-path "$workbench" --disable-sandbox -c release --product dw
binary_dir=$(swift build --package-path "$workbench" --disable-sandbox -c release --show-bin-path)
mkdir "$stage/packages"
"$binary_dir/dw" tweak pack "$source_dir" --out "$stage/packages"
artifacts=("$stage/packages/"*.dwtweak)
test "${#artifacts[@]}" -eq 1
package=${artifacts[0]}
test -f "$package"
target="$workbench/catalog/packages/$(basename "$package")"
test ! -e "$target" || { echo "package version already exists: $target" >&2; exit 1; }

mkdir -p "$stage/root/etc" "$workbench/catalog/packages"
echo 'dylib:/opt/dynject/lib/tweaks/libOther.dylib:deny' > "$stage/root/etc/dynjectd.conf"
"$binary_dir/dw" tweak install "$package" --root "$stage/root" --dry-run > "$stage/plan.txt"
cp "$package" "$target"
python3 "$here/build-index.py"
"$binary_dir/dw" repo inspect "$workbench/catalog/index.json" > /dev/null
echo "catalog package ready: $target"

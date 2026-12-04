#!/bin/bash
# Copy the checked catalog into a Pages checkout without committing or pushing it.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../.." && pwd)
pages=$(cd "${1:?usage: stage-pages.sh pages-checkout}" && pwd)
test -d "$pages/.git" || { echo 'expected a Pages git checkout' >&2; exit 1; }
remote=$(git -C "$pages" remote get-url origin)
case "$remote" in
    *Nininunz/nininunz.github.io.git) ;;
    *) echo 'expected Nininunz/nininunz.github.io as origin' >&2; exit 1 ;;
esac

python3 "$here/build-index.py"
# the index must carry a good signature from the pinned key: Workbench refuses the default catalog without one.
swift "$here/sign-index.swift" --verify
target="$pages/dynject"
mkdir -p "$target/packages"
for source in "$workbench/catalog/packages/"*.dwtweak; do
    test -f "$source" || { echo 'catalog has no packages' >&2; exit 1; }
    dest="$target/packages/$(basename "$source")"
    if test -e "$dest"; then
        cmp -s "$source" "$dest" || { echo "refusing to replace published package: $dest" >&2; exit 1; }
    else
        cp "$source" "$dest"
    fi
done
cp "$workbench/catalog/index.html" "$target/index.html"
cp "$workbench/catalog/index.json" "$target/index.json"
cp "$workbench/catalog/index.json.sig" "$target/index.json.sig"
echo "staged catalog in $target"

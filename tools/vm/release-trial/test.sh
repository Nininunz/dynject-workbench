#!/bin/bash
# h2: the published Workbench release in the disposable Dynject Test VM. nothing is built here: the app and
# the engine are the public release assets. usage: test.sh <workbench-version> <engine-version>
set -euo pipefail
[ "$#" = 2 ] || { echo 'usage: test.sh <workbench-version> <engine-version>' >&2; exit 2; }
version=$1 engine_version=$2
here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../../.." && pwd)
engine=$(cd "$workbench/../dynject-fork" && pwd)
work=$(mktemp -d /private/tmp/dynject-release-trial.XXXXXX)
trap 'rm -rf "$work"' EXIT
package="$work/package"
root="$package/root"
mkdir -p "$package/assets" "$root/scripts" "$root/build" "$root/Examples" "$root/Tests/DynjectCoreTests/Fixtures"
gh release download "v$version" -R Nininunz/dynject-workbench -p "Dynject-Workbench-$version.zip" -D "$package"
gh release download "v$engine_version" -R Nininunz/dynject -D "$package/assets"
mkdir "$work/unpacked"
ditto -x -k "$package/Dynject-Workbench-$version.zip" "$work/unpacked"
xcrun stapler validate "$work/unpacked/Dynject Workbench.app" >/dev/null || { echo 'no stapled notarization ticket' >&2; exit 1; }
# what the smoke script reads beside the app, from the release's own tag
for file in scripts/ui-smoke-test.sh Examples/ExampleTweak.workbench.plist \
    Tests/DynjectCoreTests/Fixtures/dynjectd-excerpt.log Tests/DynjectCoreTests/Fixtures/live.conf; do
  git -C "$workbench" show "v$version:$file" > "$root/$file"
done
# the timeout knob is newer than some tags; the guest is slower than the host
cp "$workbench/scripts/ui-smoke-test.sh" "$root/scripts/ui-smoke-test.sh"
cp "$here/run.sh" "$package/run.sh"
chmod 755 "$package/run.sh" "$root/scripts/ui-smoke-test.sh"
printf '%s\n' "$version" > "$package/workbench-version.txt"
printf '%s\n' "$engine_version" > "$package/engine-version.txt"
(cd "$package" && find . -type f ! -name SHA256SUMS -print0 | xargs -0 shasum -a 256 > SHA256SUMS && shasum -a 256 -s -c SHA256SUMS)
shasum -a 256 "$package/Dynject-Workbench-$version.zip"
"$engine/tools/vm/run.sh" "$package"

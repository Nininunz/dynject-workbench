#!/bin/bash
# the build gate end to end in the disposable guest: a paused engine, what `dw doctor` says about it, and the
# allow file written the way the Daemon page's button writes it (the privileged helper script, as root).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../../.." && pwd)
engine=$(cd "$workbench/../dynject-fork" && pwd)
work=$(mktemp -d /private/tmp/dynject-engine-paused.XXXXXX)
trap 'rm -rf "$work"' EXIT
package="$work/package"
"$engine/tools/vm/build-gate/build.sh" "$package" >/dev/null
swift build --package-path "$workbench" --disable-sandbox --product dw >/dev/null
cp "$workbench/.build/debug/dw" "$package/dw"
# the script Workbench passes to `do shell script … with administrator privileges`, exactly as compiled in
python3 - "$workbench/Sources/DynjectCore/HelperScript.swift" "$package/helper.sh" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('#"""\n') + 5
open(sys.argv[2], 'w').write(text[start:text.index('"""#', start)])
PY
cp "$here/run.sh" "$package/run.sh"
chmod 755 "$package/run.sh"
(cd "$package" && find . -type f ! -name SHA256SUMS -print0 | xargs -0 shasum -a 256 > SHA256SUMS)
"$engine/tools/vm/run.sh" "$package"

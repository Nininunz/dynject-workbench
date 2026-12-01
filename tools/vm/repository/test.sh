#!/bin/bash
# A disposable guest trial of a local HTTPS repository and the normal fixture installer.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
workbench=$(cd "$here/../../.." && pwd)
engine=$(cd "$workbench/../dynject-fork" && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
package="$stage/package"
mkdir -p "$package"
asset=local.dynject.titlebadge-0.1.0.dwtweak

swift build --package-path "$workbench" --disable-sandbox -c release --product DynjectRepositoryVMTrial
binary_dir=$(swift build --package-path "$workbench" --disable-sandbox -c release --show-bin-path)
case ${1:-} in
    '')
        swift build --package-path "$workbench" --disable-sandbox -c release --product dw
        "$workbench/Examples/TitleBadge/build.sh"
        "$binary_dir/dw" tweak pack "$workbench/Examples/TitleBadge" --out "$package"
        ;;
    --catalog)
        cp "$workbench/catalog/packages/$asset" "$package/$asset"
        ;;
    *) echo 'usage: test.sh [--catalog]' >&2; exit 2 ;;
esac
cp "$binary_dir/DynjectRepositoryVMTrial" "$package/"
cp "$workbench/Tests/DynjectCoreTests/Fixtures/live.conf" "$package/live.conf"
cp "$here/run.sh" "$package/run.sh"
chmod 755 "$package/run.sh"

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=DNS:localhost' -addext 'basicConstraints=critical,CA:TRUE' \
  -keyout "$package/key.pem" -out "$package/cert.pem" >/dev/null 2>&1
chmod 600 "$package/key.pem"

size=$(stat -f %z "$package/$asset")
digest=$(shasum -a 256 "$package/$asset" | awk '{print $1}')
cat > "$package/index.json" <<EOF
{"formatVersion":1,"name":"disposable vm repository","packages":[{"identifier":"local.dynject.titlebadge","name":"Title Badge","summary":"Proof-of-concept tweak: a badge in every window's titlebar. Uses only public AppKit API.","version":"0.1.0","url":"https://localhost:18443/$asset","sha256":"$digest","size":$size}]}
EOF

(cd "$package" && shasum -a 256 DynjectRepositoryVMTrial "$asset" live.conf run.sh key.pem cert.pem index.json > SHA256SUMS)
"$engine/tools/vm/run.sh" "$package"

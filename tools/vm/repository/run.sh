#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
test "$(hostname)" = Dynject-Test.local
mkdir -p results fixture/etc fixture/lib/tweaks fixture/Tweaks
shasum -a 256 -s -c SHA256SUMS
cp live.conf fixture/etc/dynjectd.conf

export CURL_CA_BUNDLE="$PWD/cert.pem"
/usr/bin/openssl s_server -accept 18443 -cert cert.pem -key key.pem -WWW > results/server.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
ready=0
for attempt in $(seq 1 30); do
    if /usr/bin/curl --fail --silent --show-error --cacert cert.pem https://localhost:18443/index.json >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 1
done
test "$ready" = 1 || { echo 'local HTTPS repository did not become ready' >&2; exit 1; }

./DynjectRepositoryVMTrial 'https://localhost:18443/index.json' local.dynject.titlebadge 0.1.0 "$PWD/fixture" \
  > results/summary.txt 2> results/trial.err
cat results/summary.txt

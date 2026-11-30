#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
results="$here/results"
mkdir -p "$results"
fail() { echo "STOPPED engine installer: $*" | tee "$results/summary.txt" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail 'root required'
[ "$(hostname)" = Dynject-Test.local ] || fail 'wrong guest'
[ "$(sw_vers -buildVersion)" = 26B131 ] || fail 'wrong macOS build'
(cd "$here" && shasum -a 256 -s -c SHA256SUMS) > "$results/checksums.txt" || fail 'bundle checksum mismatch'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'baseline daemon count'
archive=$(find "$here/assets" -maxdepth 1 -name '*.zip' -print -quit)
[ -n "$archive" ] || fail 'release archive missing'
ditto -x -k --norsrc --noextattr --noqtn --noacl "$archive" "$here/extracted" || fail 'could not extract test helper'
test_helper="$here/extracted/dynject-engine/amfid_state"
[ "$("$test_helper")" = ORIGINAL ] || fail 'baseline amfid state'
engine_hashes() {
  for path in /opt/dynject/bin/dynjectd /opt/dynject/bin/dynject_loader /opt/dynject/bin/amfid_state \
    /Library/LaunchDaemons/com.dynject.dynjectd.plist; do
    if [ -f "$path" ]; then shasum -a 256 "$path"; else echo "MISSING  $path"; fi
  done
}
tweak_hashes() { find /opt/dynject/lib/tweaks -type f -exec shasum -a 256 {} + | sort | shasum -a 256 | cut -d ' ' -f 1; }
engine_hashes > "$results/before-engine.txt"
config_before=$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)
tweaks_before=$(tweak_hashes)

if "$here/DynjectEngineInstallVM" "$here/assets" --migrate --fail-after-restart > "$results/rollback.log" 2>&1; then
  fail 'injected failure was accepted'
fi
grep -Fq 'verified rollback completed' "$results/rollback.log" || fail 'rollback did not report verified completion'
engine_hashes > "$results/after-rollback-engine.txt"
cmp -s "$results/before-engine.txt" "$results/after-rollback-engine.txt" || fail 'old engine hashes were not restored'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during rollback'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during rollback'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'rollback daemon count'
[ "$("$test_helper")" = ORIGINAL ] || fail 'rollback amfid state'

"$here/DynjectEngineInstallVM" "$here/assets" --migrate > "$results/install.log" 2>&1 || fail 'real VM install failed'
"$here/dw" engine status > "$results/managed-status.txt" 2>&1 || fail 'receipt verification failed'
grep -Fq 'engine: managed' "$results/managed-status.txt" || fail 'engine is not managed'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during install'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during install'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'installed daemon count'
[ "$(/opt/dynject/bin/amfid_state)" = ORIGINAL ] || fail 'installed amfid state'
echo 'DONE engine installer: injected rollback restored baseline; managed install preserved config and tweaks; one daemon; amfid ORIGINAL' | tee "$results/summary.txt"

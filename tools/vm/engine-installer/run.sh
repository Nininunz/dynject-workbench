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
if "$here/DynjectEngineInstallVM" --recover > "$results/unprotected-refusal.log" 2>&1; then
  fail 'user-directory executable was accepted'
fi
grep -Fq 'must run from the installed root-owned helper path' "$results/unprotected-refusal.log" || fail 'wrong unprotected-executable refusal'
installed_helper=/Library/PrivilegedHelperTools/com.dynject.engine-install-vm
reviewed_digest=$(cat "$here/helper.sha256")
if "$here/deploy.sh" "$here/DynjectEngineInstallVM" "$(printf '0%.0s' {1..64})" > "$results/bad-digest-refusal.log" 2>&1; then
  fail 'wrong helper digest was accepted'
fi
grep -Fq 'digest differs from reviewed digest' "$results/bad-digest-refusal.log" || fail 'wrong bad-digest refusal'
sudo -u test sudo -k || fail 'could not clear test user authorization'
sudo -u test sudo -n "$here/deploy.sh" "$here/DynjectEngineInstallVM" "$reviewed_digest" > "$results/deploy.log" 2>&1 || fail 'protected helper deployment failed'
[ "$(stat -f '%u:%g:%Lp' "$installed_helper")" = '0:0:700' ] || fail 'protected helper ownership or mode changed'
if sudo -u test "$installed_helper" --recover > "$results/unprivileged-refusal.log" 2>&1; then
  fail 'unprivileged helper execution was accepted'
fi
admin_install() {
  sudo -u test sudo -k || return
  sudo -u test sudo -n "$installed_helper" "$@"
}
sudo -u test "$here/dw" engine plan "$here/assets" > "$results/user-plan.txt" 2>&1 || fail 'unprivileged release plan failed'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'baseline daemon count'
archive=$(find "$here/assets" -maxdepth 1 -name '*.zip' -print -quit)
[ -n "$archive" ] || fail 'release archive missing'
ditto -x -k --norsrc --noextattr --noqtn --noacl "$archive" "$here/extracted" || fail 'could not extract test helper'
test_helper="$here/extracted/dynject-engine/amfid_state"
[ "$("$test_helper")" = ORIGINAL ] || fail 'baseline amfid state'
# Give the disposable guest a differently signed daemon, so replacement and
# recovery exercise different bytes while preserving the real entitlements.
codesign --force --sign - --identifier dynject.vm.legacy --preserve-metadata=entitlements /opt/dynject/bin/dynjectd > "$results/legacy-sign.log" 2>&1 || fail 'could not sign changed VM baseline'
codesign --verify --strict /opt/dynject/bin/dynjectd || fail 'changed VM baseline signature invalid'
[ "$(shasum -a 256 /opt/dynject/bin/dynjectd | cut -d ' ' -f 1)" != "$(shasum -a 256 "$here/extracted/dynject-engine/dynjectd" | cut -d ' ' -f 1)" ] || fail 'VM baseline daemon did not change'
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

if admin_install "$here/assets" --migrate --fail-after-restart > "$results/rollback.log" 2>&1; then
  fail 'injected failure was accepted'
fi
grep -Fq 'verified rollback completed' "$results/rollback.log" || fail 'rollback did not report verified completion'
engine_hashes > "$results/after-rollback-engine.txt"
cmp -s "$results/before-engine.txt" "$results/after-rollback-engine.txt" || fail 'old engine hashes were not restored'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during rollback'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during rollback'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'rollback daemon count'
[ "$("$test_helper")" = ORIGINAL ] || fail 'rollback amfid state'

if admin_install "$here/assets" --migrate --crash-after-write > "$results/crash.log" 2>&1; then
  fail 'crash hook was accepted'
fi
engine_hashes > "$results/after-crash-engine.txt"
cmp -s "$results/before-engine.txt" "$results/after-crash-engine.txt" && fail 'crash hook did not leave a partial write'
admin_install --recover > "$results/recovery.log" 2>&1 || fail 'pending transaction recovery failed'
grep -Fq 'RECOVERED:' "$results/recovery.log" || fail 'recovery did not report pending transaction'
engine_hashes > "$results/after-recovery-engine.txt"
cmp -s "$results/before-engine.txt" "$results/after-recovery-engine.txt" || fail 'crash recovery did not restore old engine'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during crash recovery'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during crash recovery'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'recovery daemon count'
[ "$("$test_helper")" = ORIGINAL ] || fail 'recovery amfid state'

admin_install "$here/assets" --migrate > "$results/install.log" 2>&1 || fail 'real VM install failed'
"$here/dw" engine status > "$results/managed-status.txt" 2>&1 || fail 'receipt verification failed'
grep -Fq 'engine: managed' "$results/managed-status.txt" || fail 'engine is not managed'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during install'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during install'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'installed daemon count'
[ "$(/opt/dynject/bin/amfid_state)" = ORIGINAL ] || fail 'installed amfid state'
echo 'DONE engine installer: protected helper, fresh guest sudo calls, changed daemon bytes, rollback, crash recovery, managed install; config and tweaks preserved; one daemon; amfid ORIGINAL' | tee "$results/summary.txt"

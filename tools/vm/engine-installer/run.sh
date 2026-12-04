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
if "$here/DynjectEngineInstall" --recover > "$results/unprotected-host-refusal.log" 2>&1; then
  fail 'user-directory host executable was accepted'
fi
grep -Fq 'must run from the installed root-owned helper path' "$results/unprotected-host-refusal.log" || fail 'wrong unprotected host refusal'
installed_helper=/Library/PrivilegedHelperTools/com.dynject.engine-install-vm
host_helper=/Library/PrivilegedHelperTools/com.dynject.engine-install
reviewed_digest=$(cat "$here/helper-vm.sha256")
host_digest=$(cat "$here/helper-host.sha256")
if "$here/deploy.sh" vm "$here/DynjectEngineInstallVM" "$(printf '0%.0s' {1..64})" > "$results/bad-digest-refusal.log" 2>&1; then
  fail 'wrong helper digest was accepted'
fi
grep -Fq 'digest differs from reviewed digest' "$results/bad-digest-refusal.log" || fail 'wrong bad-digest refusal'
sudo -u test sudo -k || fail 'could not clear test user authorization'
sudo -u test sudo -n "$here/deploy.sh" vm "$here/DynjectEngineInstallVM" "$reviewed_digest" > "$results/deploy.log" 2>&1 || fail 'protected helper deployment failed'
[ "$(stat -f '%u:%g:%Lp' "$installed_helper")" = '0:0:700' ] || fail 'protected helper ownership or mode changed'
host_record="$host_helper.info"
[ "$("$here/DynjectEngineInstall" --version)" = "$(cat "$here/installer-version.txt")" ] || fail 'host helper reports the wrong installer version'
if [ ! -e "$host_helper" ]; then
  # no helper yet: dw must say so and never reach the administrator prompt.
  if sudo -u test "$here/dw" engine install "$here/assets" --yes --migrate > "$results/no-helper-refusal.log" 2>&1; then
    fail 'dw asked for an install with no host helper'
  fi
  grep -Fq 'helper is not installed' "$results/no-helper-refusal.log" || fail 'wrong missing-helper refusal'
fi
if "$here/bootstrap-host.sh" --install-it "$here/DynjectEngineInstall" "$(printf '0%.0s' {1..64})" > "$results/bad-host-digest-refusal.log" 2>&1; then
  fail 'host bootstrap accepted a wrong digest'
fi
grep -Fq 'digest differs from reviewed digest' "$results/bad-host-digest-refusal.log" || fail 'wrong host bootstrap digest refusal'
sudo -u test sudo -k || fail 'could not clear test user authorization'
sudo -u test sudo -n "$here/bootstrap-host.sh" --install-it "$here/DynjectEngineInstall" "$host_digest" > "$results/deploy-host.log" 2>&1 || fail 'protected host helper deployment failed'
[ "$(stat -f '%u:%g:%Lp' "$host_helper")" = '0:0:700' ] || fail 'protected host helper ownership or mode changed'
[ "$(stat -f '%u:%g:%Lp' "$host_record")" = '0:0:644' ] || fail 'host helper record ownership or mode is wrong'
[ "$(cat "$host_record")" = "$(printf 'installer=%s\nsha256=%s' "$(cut -d ' ' -f 2 "$here/installer-version.txt")" "$host_digest")" ] || fail 'host helper record content is wrong'
sudo -u test "$here/dw" engine status > "$results/helper-status.txt" 2>&1 || fail 'engine status failed'
grep -Fq "installer helper: version $(cut -d ' ' -f 2 "$here/installer-version.txt")" "$results/helper-status.txt" || fail 'dw does not see the helper version'
# an older helper, as its record tells it: refused by dw before any prompt. a missing record reads the same way.
cp "$host_record" "$results/helper-record.saved"
printf 'installer=1\nsha256=%s\n' "$host_digest" > "$host_record"
if sudo -u test "$here/dw" engine install "$here/assets" --yes --migrate > "$results/old-helper-refusal.log" 2>&1; then
  fail 'dw asked an outdated host helper for an install'
fi
grep -Fq 'installer helper on this Mac is version 1' "$results/old-helper-refusal.log" || fail 'wrong outdated-helper refusal'
rm -f "$host_record"
if sudo -u test "$here/dw" engine install "$here/assets" --yes --migrate > "$results/unrecorded-helper-refusal.log" 2>&1; then
  fail 'dw asked an unrecorded host helper for an install'
fi
grep -Fq 'predates this Workbench' "$results/unrecorded-helper-refusal.log" || fail 'wrong unrecorded-helper refusal'
install -o root -g wheel -m 644 "$results/helper-record.saved" "$host_record"
if sudo -u test "$installed_helper" --recover > "$results/unprivileged-refusal.log" 2>&1; then
  fail 'unprivileged helper execution was accepted'
fi
admin_install() {
  sudo -u test sudo -k || return
  sudo -u test sudo -n "$installed_helper" "$@"
}
admin_host() {
  sudo -u test sudo -k || return
  sudo -u test sudo -n "$host_helper" "$@"
}
sudo -u test "$here/dw" engine plan "$here/assets" > "$results/user-plan.txt" 2>&1 || fail 'unprivileged release plan failed'
sudo -u test "$here/dw" engine install "$here/assets" > "$results/user-install-dry-run.txt" 2>&1 || fail 'unprivileged install review failed'
grep -Fq 'dry run; add --yes' "$results/user-install-dry-run.txt" || fail 'install review did not remain read-only'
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
manifest_digest=$(shasum -a 256 "$here/assets/dynject-engine.json" | cut -d ' ' -f 1)
current_fingerprint=$(sudo -u test "$here/dw" engine status | awk '/^installation SHA-256:/{print $3}')
[ "${#current_fingerprint}" = 64 ] || fail 'could not read reviewed installation fingerprint'
if admin_host "$here/assets" --expect-manifest "$manifest_digest" --expect-current "$current_fingerprint" > "$results/migration-refusal.log" 2>&1; then
  fail 'host helper accepted migration without explicit review flag'
fi
grep -Fq 'migration review is required' "$results/migration-refusal.log" || fail 'wrong migration refusal'
if admin_host "$here/assets" --expect-manifest "$manifest_digest" --expect-current "$current_fingerprint" --migrate --crash-after-write > "$results/host-fault-refusal.log" 2>&1; then
  fail 'host helper accepted a VM fault flag'
fi
grep -Fq 'invalid installer arguments' "$results/host-fault-refusal.log" || fail 'wrong host fault refusal'
if admin_host "$here/assets" --expect-manifest "$(printf '0%.0s' {1..64})" --expect-current "$current_fingerprint" --migrate > "$results/manifest-refusal.log" 2>&1; then
  fail 'host helper accepted a package changed after review'
fi
grep -Fq 'package manifest changed after review' "$results/manifest-refusal.log" || fail 'wrong manifest mismatch refusal'
if admin_host "$here/assets" --expect-manifest "$manifest_digest" --expect-current "$(printf '0%.0s' {1..64})" --migrate > "$results/current-refusal.log" 2>&1; then
  fail 'host helper accepted an installation changed after review'
fi
grep -Fq 'installed engine changed after review' "$results/current-refusal.log" || fail 'wrong current-state mismatch refusal'
engine_hashes > "$results/after-host-refusals-engine.txt"
cmp -s "$results/before-engine.txt" "$results/after-host-refusals-engine.txt" || fail 'host refusal changed engine bytes'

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

if [ -f "$here/interactive-auth" ]; then
  launchctl asuser 501 sudo -u test "$here/dw" engine install "$here/assets" --yes --migrate > "$results/install.log" 2>&1 &
  auth_pid=$!
  (sleep 180; kill "$auth_pid" 2>/dev/null || true) >/dev/null 2>&1 &
  watch_pid=$!
  if ! wait "$auth_pid"; then
    kill "$watch_pid" 2>/dev/null || true
    fail 'one-shot Workbench administrator install failed or timed out'
  fi
  kill "$watch_pid" 2>/dev/null || true
  grep -Fq 'verified: managed engine' "$results/install.log" || fail 'dw did not verify the installed receipt'
  authorization='interactive guest authorization'
else
  admin_host "$here/assets" --expect-manifest "$manifest_digest" --expect-current "$current_fingerprint" --migrate > "$results/install.log" 2>&1 || fail 'host helper install in VM failed'
  authorization='guest sudo authorization'
fi
"$here/dw" engine status > "$results/managed-status.txt" 2>&1 || fail 'receipt verification failed'
grep -Fq 'engine: managed' "$results/managed-status.txt" || fail 'engine is not managed'
[ "$(shasum -a 256 /opt/dynject/etc/dynjectd.conf | cut -d ' ' -f 1)" = "$config_before" ] || fail 'config changed during install'
[ "$(tweak_hashes)" = "$tweaks_before" ] || fail 'tweaks changed during install'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'installed daemon count'
[ "$(/opt/dynject/bin/amfid_state)" = ORIGINAL ] || fail 'installed amfid state'
echo "DONE engine installer: protected VM and host helpers, $authorization, changed daemon bytes, rollback, crash recovery, managed install; config and tweaks preserved; one daemon; amfid ORIGINAL" | tee "$results/summary.txt"

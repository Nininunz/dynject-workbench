#!/bin/bash
# runs as root in the Dynject Test guest. see test.sh.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
results="$here/results"
mkdir -p "$results"
fail() { echo "STOPPED release trial: $*" | tee "$results/summary.txt" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail 'root required'
[ "$(hostname)" = Dynject-Test.local ] || fail 'wrong guest'
(cd "$here" && shasum -a 256 -s -c SHA256SUMS) || fail 'bundle checksum mismatch'
version=$(cat "$here/workbench-version.txt")
engine_version=$(cat "$here/engine-version.txt")
job=system/com.dynject.dynjectd
log=/opt/dynject/log/dynjectd.log
reports=/Library/Logs/DiagnosticReports
as_user() { launchctl asuser 501 sudo -u test "$@"; }

# 1. the released app, as a download would leave it
ditto -x -k "$here/Dynject-Workbench-$version.zip" "$here/root/build" || fail 'could not unpack the release'
app="$here/root/build/Dynject Workbench.app"
dw="$app/Contents/MacOS/dw"
codesign --verify --deep --strict "$app" > "$results/codesign.txt" 2>&1 || fail 'app signature invalid'
# the stapled ticket is checked on the host (test.sh): the guest has no developer tools for stapler.
spctl -a -t exec -vv "$app" > "$results/gatekeeper.txt" 2>&1 || fail 'Gatekeeper does not accept the app'
grep -q 'Notarized Developer ID' "$results/gatekeeper.txt" || fail 'not assessed as notarized Developer ID'
"$dw" --version > "$results/dw-version.txt" 2>&1
grep -Fq "dynject-workbench $version" "$results/dw-version.txt" || fail 'dw reports another version'
chown -R test "$here/root"

# 2. the released dw verifies the published engine package, then that engine is put in place directly
#    (the installer path has its own trial, tools/vm/engine-installer)
as_user "$dw" engine plan "$here/assets" > "$results/engine-plan.txt" 2>&1 || fail 'released dw refused the published engine package'
grep -Fq "engine $engine_version" "$results/engine-plan.txt" || fail 'plan names another engine'
ditto -x -k "$here"/assets/dynject-engine-*.zip "$here/engine" || fail 'could not unpack the engine'
for name in dynjectd dynject_loader amfid_state; do
  install -o root -g wheel -m 755 "$here/engine/dynject-engine/$name" "/opt/dynject/bin/$name" || fail "could not place $name"
done

daemon_gone() { local i; for i in $(seq 1 "$1"); do pgrep -x dynjectd >/dev/null || return 0; sleep 0.2; done; return 1; }
start_engine() {
  local i before; before=$(grep -cF 'events:' "$log" 2>/dev/null); before=${before:-0}
  launchctl kickstart -k "$job" >/dev/null 2>&1
  for i in $(seq 1 100); do
    sleep 0.2
    if [ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] && ! pgrep -x dynject_loader >/dev/null &&
       [ "$(grep -cF 'events:' "$log" 2>/dev/null)" -gt "$before" ]; then return 0; fi
  done
  return 1
}
doctor() { as_user "$dw" doctor > "$results/doctor-$1.txt" 2>&1; true; }
new_report() { # waits for a dynjectd crash report newer than the marker file
  local i; for i in $(seq 1 150); do
    [ -n "$(find "$reports" -name 'dynjectd*.ips' -newer "$here/marker" -print -quit 2>/dev/null)" ] && return 0
    sleep 0.2
  done; return 1
}
expect() { grep -Fqi "$2" "$results/doctor-$1.txt" || fail "doctor ($1) does not say: $2"; }

start_engine || fail 'published engine did not start'
[ "$(/opt/dynject/bin/amfid_state)" = ORIGINAL ] || fail 'amfid entry is not original after start'
doctor running
grep -Fqi "isn't running" "$results/doctor-running.txt" && fail 'doctor says a running daemon is not running'

# 3. why the engine isn't running, from real logs and real crash reports
pkill -TERM -x dynjectd; daemon_gone 25 || fail 'daemon ignored SIGTERM'
doctor requested; expect requested 'stopped on request'

start_engine || fail 'engine did not start again (1)'
touch "$here/marker"; sleep 1
pkill -STOP -x dynjectd
as_user open -g -a TextEdit >/dev/null 2>&1 &
daemon_gone 100 || { pkill -KILL -x dynjectd; fail 'macOS did not stop the frozen daemon'; }
new_report || fail 'no crash report for the daemon macOS stopped'
doctor system; expect system 'stopped by macos'
pkill -x TextEdit 2>/dev/null

start_engine || fail 'engine did not start again (2)'
touch "$here/marker"; sleep 1
pkill -SEGV -x dynjectd; daemon_gone 50 || fail 'daemon survived SIGSEGV'
new_report || fail 'no crash report for the crashed daemon'
doctor crashed; expect crashed 'crashed'
grep -Fqi 'stopped by macos' "$results/doctor-crashed.txt" && fail 'a plain crash was blamed on macOS'
cp "$reports"/dynjectd*.ips "$results/" 2>/dev/null

start_engine || fail 'engine did not start again (3)'
[ "$(/opt/dynject/bin/amfid_state)" = ORIGINAL ] || fail 'amfid entry is not original at the end'
doctor recovered
grep -Fqi "isn't running" "$results/doctor-recovered.txt" && fail 'doctor says the recovered daemon is not running'

# 4. the ui smoke test, with the released app, in the guest's desktop session
as_user env DW_SMOKE_TIMEOUT=600 /bin/sh "$here/root/scripts/ui-smoke-test.sh" > "$results/smoke.txt" 2>&1
smoke=$?
cp "$here/root/build/smoke-report/report.json" "$results/smoke-report.json" 2>/dev/null
[ "$smoke" = 0 ] || fail "ui smoke test failed (exit $smoke): $(grep -E 'FAIL|passed|timed out' "$results/smoke.txt" | tail -3 | tr '\n' ' ')"
passed=$(grep -E '^\[smoke\] [0-9]+/[0-9]+ passed' "$results/smoke.txt" | tail -1)
echo "DONE release trial: Workbench $version notarized and accepted by Gatekeeper; engine $engine_version verified by the released dw and started; doctor named stopped on request, stopped by macOS and crashed from real logs and reports; engine recovered, amfid ORIGINAL; ui smoke test $passed" | tee "$results/summary.txt"

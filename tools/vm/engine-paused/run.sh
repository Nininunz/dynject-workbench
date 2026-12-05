#!/bin/bash
# runs as root in the Dynject Test guest. see test.sh.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
results="$here/results"; sum="$results/summary.txt"
mkdir -p "$results"; : > "$sum"
note() { echo "$*" | tee -a "$sum"; }
fail() { note "STOPPED engine paused: $*"; exit 1; }
[ "$(id -u)" = 0 ] || fail 'root required'
[ "$(hostname)" = Dynject-Test.local ] || fail 'wrong guest'
build=$(sw_vers -buildVersion)
tw=/opt/dynject/lib/tweaks; base=$tw/libDynjectBaseline.dylib
conf=/opt/dynject/etc/dynjectd.conf; allow=/opt/dynject/etc/allow-build
log=/opt/dynject/log/dynjectd.log; job=system/com.dynject.dynjectd; state=/opt/dynject/bin/amfid_state
as_user() { launchctl asuser 501 sudo -u test "$@"; }

install -o root -g wheel -m 755 "$here/libDynjectBaseline.dylib" "$base" || fail 'baseline dylib'
install -o root -g wheel -m 755 "$here/amfid_state" "$state" || fail 'amfid_state'
install -o root -g wheel -m 755 "$here/dynjectd.new" /opt/dynject/bin/dynjectd || fail 'daemon'
install -o root -g wheel -m 755 "$here/loader.other" /opt/dynject/bin/dynject_loader || fail 'loader'
sha=$(shasum -a 256 "$base" | awk '{print $1}')
printf 'ui_apps:yes\nskip_helpers:yes\ndylib-approval:enforce\ndylib:%s\ndylib-sha256:%s:%s\n' "$base" "$base" "$sha" > "$conf"
chown root:wheel "$conf"; chmod 644 "$conf"; rm -f "$allow"
chmod 755 "$here" "$here/dw"

# 1. the engine pauses itself; doctor says so, with both builds, and not as "did not start"
pkill -TERM -x dynjectd; sleep 1
mark=$(wc -l < "$log" | tr -d ' ')
launchctl kickstart -k "$job" >/dev/null 2>&1; sleep 3
tail -n +$((mark + 1)) "$log" | grep -q 'dynject_loader: PAUSED' || fail 'the loader did not pause'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 0 ] || fail 'a daemon is running while paused'
as_user "$here/dw" doctor > "$results/doctor-paused.txt" 2>&1
grep -i "isn't running" "$results/doctor-paused.txt" | tee -a "$sum" | grep -qi 'paused: macos changed' || fail 'doctor does not say paused'
grep -i "isn't running" "$results/doctor-paused.txt" | grep -q "$build" || fail 'doctor does not name the running build'
grep -i "isn't running" "$results/doctor-paused.txt" | grep -q '26A000' || fail 'doctor does not name the tested build'

# 2. the allow file, written as the button writes it: the user stages "<build>\n", root runs the helper script
staged=/Users/test/allow-build.staged
as_user /bin/sh -c "printf '%s\n' '$build' > '$staged'"
digest=$(shasum -a 256 "$staged" | awk '{print $1}')
/bin/sh -c "$(cat "$here/helper.sh")" sh install "$allow" "$staged" "$digest" - restart > "$results/helper.txt" 2>&1
helper=$?
[ "$helper" = 0 ] && grep -q '^DW ok' "$results/helper.txt" || fail "the helper script failed ($helper): $(tail -2 "$results/helper.txt" | tr '\n' ' ')"
[ "$(stat -f '%u:%g:%Lp' "$allow")" = '0:0:644' ] || fail "allow file owner or mode: $(stat -f '%u:%g:%Lp' "$allow")"
[ "$(cat "$allow")" = "$build" ] || fail 'allow file content'
tail -n +$((mark + 1)) "$log" | grep -q 'dynject_loader: WARNING macOS build' || fail 'the loader did not accept the allow file'
[ "$(pgrep -x dynjectd | wc -l | tr -d ' ')" = 1 ] || fail 'no single daemon after allowing'
[ "$("$state")" = ORIGINAL ] || fail 'amfid entry is not original'
as_user open -g -a TextEdit >/dev/null 2>&1; sleep 3
pid=$(pgrep -x TextEdit | head -1)
[ -n "$pid" ] && lsof -p "$pid" 2>/dev/null | grep -Fq libDynjectBaseline.dylib || fail 'TextEdit was not injected after allowing'
as_user "$here/dw" doctor > "$results/doctor-allowed.txt" 2>&1
grep -q 'dynjectd running (pid' "$results/doctor-allowed.txt" || fail 'doctor does not see the daemon running'
note "  allow file written by the helper script: root:wheel 644, holds $build; loader warned and started; TextEdit injected"
note "    $(tail -n +$((mark + 1)) "$log" | grep -m1 'WARNING macOS build' | cut -c1-200)"
pkill -x TextEdit 2>/dev/null
note 'DONE engine paused: doctor names the pause and both builds; the allow file Workbench writes is accepted by the loader'

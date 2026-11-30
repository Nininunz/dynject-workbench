#!/bin/bash
# VM-only bootstrap. Root rechecks the exact helper bytes before a protected copy.
set -euo pipefail
[ "$#" = 3 ] || { echo 'usage: deploy.sh vm|host /absolute/helper 64-hex-sha256' >&2; exit 2; }
kind=$1
source=$2
expected=$3
case "$kind" in vm|host) ;; *) echo 'invalid helper kind' >&2; exit 2 ;; esac
case "$source" in /*) ;; *) echo 'absolute source required' >&2; exit 2 ;; esac
[[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { echo 'invalid expected SHA-256' >&2; exit 2; }
[ "$(id -u)" = 0 ] && [ "$(hostname)" = Dynject-Test.local ] && [ "$(sw_vers -buildVersion)" = 26B131 ] || {
  echo 'VM root on the fixed build required' >&2; exit 2
}
if [ "$kind" = vm ]; then
  target=/Library/PrivilegedHelperTools/com.dynject.engine-install-vm
else
  target=/Library/PrivilegedHelperTools/com.dynject.engine-install
fi
actual=$(shasum -a 256 "$source" | cut -d ' ' -f 1)
[ "$actual" = "$expected" ] || { echo 'source helper digest differs from reviewed digest' >&2; exit 1; }
codesign --verify --strict "$source" || { echo 'source helper code signature invalid' >&2; exit 1; }
install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
[ "$(stat -f '%u:%g:%HT' /Library/PrivilegedHelperTools)" = '0:0:Directory' ] || {
  echo 'protected helper directory is unsafe' >&2; exit 1
}
staged="$target.new.$$"
trap 'rm -f "$staged"' EXIT
install -o root -g wheel -m 700 "$source" "$staged"
[ "$(shasum -a 256 "$staged" | cut -d ' ' -f 1)" = "$expected" ] || {
  echo 'staged helper digest differs from reviewed digest' >&2; exit 1
}
codesign --verify --strict "$staged" || { echo 'staged helper code signature invalid' >&2; exit 1; }
mv -f "$staged" "$target"
[ "$(stat -f '%u:%g:%Lp' "$target")" = '0:0:700' ] || { echo 'protected helper owner or mode invalid' >&2; exit 1; }
[ "$(shasum -a 256 "$target" | cut -d ' ' -f 1)" = "$expected" ] || { echo 'installed helper digest differs from reviewed digest' >&2; exit 1; }
echo "OK: protected VM helper digest $expected"

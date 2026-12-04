#!/bin/sh
# test-all: every test that leaves the live system alone, one summary at the end.
#
#   scripts/test-all.sh           unit tests, the app, every bundled tweak's build and test host, and a fresh
#                                 `dw new` tweak taken through build, install, list and uninstall in a fake root
#                                 (~2 min). the test hosts are accessory apps: they never take focus.
#   scripts/test-all.sh --quick   unit tests and builds only (no test hosts)
#   scripts/test-all.sh --all     also respring-e2e, bridge-e2e and the ui smoke test. those open test apps, load
#                                 a temporary agent and drive workbench's ui (accessibility permission).
#   scripts/test-all.sh --stop    stop at the first failure
#   scripts/test-all.sh --changed <ref>   only the steps the files changed since <ref> can affect (CI uses this).
#                                 a file it has no rule for, or a ref git can't diff, runs everything.
#   scripts/test-all.sh --part <swift|app|settingsloader|tweaks|template>   one part of the steps; CI runs the
#                                 five side by side.
#
# never touched: /opt/dynject, the live config, real apps, the real agents and dynject.* keys.
# logs: .build/test-all/<step>.log. exit 1 if anything failed.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOGS="$ROOT/.build/test-all"
mode=default stop=0 base="" only="" part=""
while [ $# -gt 0 ]; do
  case $1 in
    --quick) mode=quick ;; --all) mode=all ;; --stop) stop=1 ;;
    --part)
      case ${2:-} in swift|app|settingsloader|tweaks|template) part=$2; shift ;; *) echo "test-all: --part needs swift, app, settingsloader, tweaks or template" >&2; exit 2 ;; esac ;;
    --changed) [ $# -ge 2 ] || { echo "test-all: --changed needs a ref" >&2; exit 2; }; base=$2; shift ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "test-all: unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

# --changed: which steps the changed files can affect, as " name name " in $only ("" runs everything).
# the swift package's steps also cover the tweak manifests and sources the unit tests read, and the dw the
# template steps drive. anything without a rule here (TweakSDK, scripts, the workflow) runs the lot.
pick() { for s in "$@"; do only="$only$s "; done; }
select_steps() {
  files=$(git -C "$ROOT" diff --name-only "$base" HEAD 2>/dev/null) || { echo "test-all: can't diff $base, running everything"; return; }
  only=" "
  package="swift-test app settingsloader template template-host dev-once"
  oldifs=$IFS; IFS='
'
  for f in $files; do
    IFS=$oldifs
    case $f in
      *.md|docs/*|updates/*|tools/*|LICENSE*|.gitignore) ;;
      Package.swift|Package.resolved|Sources/*|Resources/*|Tests/Dynject*|scripts/build-app.sh)
        # shellcheck disable=SC2086
        pick $package ;;
      Tweaks/MenuLoader/*) pick swift-test menuloader menuloader-host ;;
      Tweaks/SettingsLoader/*) pick swift-test settingsloader ;;
      Tweaks/Inspector/*) pick swift-test inspector inspector-host ;;
      Examples/TitleBadge/*) pick swift-test titlebadge titlebadge-host ;;
      Examples/*) pick swift-test ;;
      catalog/*) pick swift-test ;;   # a unit test checks the index's signature
      Tests/ImportHost/*) pick imports-host ;;
      Tests/HooksHost/*) pick hooks-host ;;
      Tests/InlineHost/*) pick inline-host ;;
      Tests/CrashHost/*) pick crash-host ;;
      *) echo "test-all: $f has no rule, running everything"; only=""; return ;;
    esac
  done
  IFS=$oldifs
}
[ -z "$base" ] || select_steps
rm -rf "$LOGS"; mkdir -p "$LOGS"
passed=0 failed=0 skipped=0 failures="" start=$(date +%s)

finish() {
  echo
  if [ "$skipped" -gt 0 ]; then skip=", $skipped skipped (unchanged since $base)"; else skip=""; fi
  echo "$passed passed, $failed failed$skip in $(( $(date +%s) - start ))s ($mode${part:+, $part})"
  [ "$failed" -eq 0 ] || { printf 'failed:%s\n' "$failures"; exit 1; }
  exit 0
}

# What a passing step's log says about itself, for the summary line.
note() {
  case $1 in
    swift-test)
      awk "/Test Suite '.*\\.xctest' (passed|failed)/{x=1;next} x&&/Executed/{n+=\$2;x=0} END{if(n)print \"  \" n \" tests\"}" "$2" ;;
    *-host)
      awk '/[0-9]+ checks/{for(i=1;i<NF;i++)if($(i+1)~/^checks/&&$i~/^[0-9]+$/){n+=$i}} END{if(n)print "  " n " checks"}' "$2" ;;
  esac
}

# The part a step belongs to (--part). The unit tests, the app and SettingsLoader each compile the package's sources
# their own way (debug, release, per architecture), about three minutes apiece after a change to DynjectCore, so
# each is a part of its own. then the two big tweaks and their test hosts; and the example tweak, the `dw new`
# template (it builds dw) and the sdk's own hosts.
part_of() {
  case $1 in
    swift-test) echo swift ;;
    app) echo app ;;
    settingsloader) echo settingsloader ;;
    menuloader*|inspector*) echo tweaks ;;
    *) echo template ;;
  esac
}

# step <name> <command...>: runs it from the repo root, output to its log.
step() {
  name=$1; shift
  [ -z "$part" ] || [ "$(part_of "$name")" = "$part" ] || return 0
  case ${only:-" $name "} in *" $name "*) ;; *) skipped=$((skipped + 1)); return ;; esac
  log="$LOGS/$name.log"
  printf '%-22s ' "$name"
  t0=$(date +%s)
  (cd "$ROOT" && "$@") >"$log" 2>&1; rc=$?
  dt=$(( $(date +%s) - t0 ))
  if [ "$rc" -eq 0 ]; then
    passed=$((passed + 1)); printf '✓ %4ss%s\n' "$dt" "$(note "$name" "$log")"
  else
    failed=$((failed + 1)); failures="$failures $name"
    printf '✗ %4ss  exit %s, log: %s\n' "$dt" "$rc" "${log#"$ROOT"/}"
    tail -20 "$log" | sed 's/^/      /'
    [ "$stop" -eq 0 ] || finish
  fi
}

# shellcheck disable=SC2329  # called through step
in_dir() { (cd "$1" && shift && "$@"); }

# A tweak as an author starts one: dw new, build, then install, list and uninstall against a fake root
# (restarts simulated, no administrator prompt).
# shellcheck disable=SC2329  # called through step
template() {
  dw="$ROOT/.build/debug/dw" t="$LOGS/template"
  swift build --product dw &&
  "$dw" new TestAllTweak --app com.apple.TextEdit --dir "$t/TestAllTweak" &&
  in_dir "$t/TestAllTweak" ./build.sh &&
  # dynjectd won't run with no dylib line, so uninstall refuses to remove the last one: start with another.
  mkdir -p "$t/root/etc" && echo "dylib:/opt/dynject/lib/tweaks/libOther.dylib:deny" > "$t/root/etc/dynjectd.conf" &&
  "$dw" tweak install "$t/TestAllTweak" --root "$t/root" &&
  "$dw" tweak list --root "$t/root" | tee "$t/list.txt" &&
  grep -q "DynjectHook" "$t/list.txt" &&
  "$dw" tweak uninstall "$t/TestAllTweak/TestAllTweak.workbench.plist" --root "$t/root" &&
  ! grep -q TestAllTweak "$t/root/etc/dynjectd.conf"
}

# The generated tweak's own test host (`./build.sh test`), in the folder the template step made.
template_host() {
  in_dir "$LOGS/template/TestAllTweak" ./build.sh test
}

# One `dw dev` round on that tweak (build, test host, install into a fake root), then a second that finds nothing
# to install.
dev_once() {
  dw="$ROOT/.build/debug/dw" t="$LOGS/template"
  mkdir -p "$t/devroot/etc" && echo "dylib:/opt/dynject/lib/tweaks/libOther.dylib:deny" > "$t/devroot/etc/dynjectd.conf" &&
  "$dw" dev "$t/TestAllTweak" --once --root "$t/devroot" &&
  grep -q TestAllTweak "$t/devroot/etc/dynjectd.conf" &&
  "$dw" dev "$t/TestAllTweak" --once --root "$t/devroot" | tee "$t/dev2.txt" &&
  grep -q "unchanged, skipped" "$t/dev2.txt"
}

echo "test-all ($mode${part:+, $part}), logs in ${LOGS#"$ROOT"/}/"
echo
step swift-test        swift test
step app               scripts/build-app.sh
step menuloader        in_dir Tweaks/MenuLoader ./build.sh
step settingsloader    in_dir Tweaks/SettingsLoader ./build.sh
step inspector         in_dir Tweaks/Inspector ./build.sh
step titlebadge        in_dir Examples/TitleBadge ./build.sh
step template          template

if [ "$mode" != quick ]; then
  step menuloader-host Tweaks/MenuLoader/testhost/run.sh
  step inspector-host  in_dir Tweaks/Inspector ./build.sh test
  step titlebadge-host in_dir Examples/TitleBadge ./build.sh test
  step imports-host    Tests/ImportHost/run.sh
  step template-host   template_host
  step dev-once        dev_once
  step hooks-host      Tests/HooksHost/run.sh
  step inline-host     Tests/InlineHost/run.sh
  step crash-host      Tests/CrashHost/run.sh
fi

if [ "$mode" = all ]; then
  step respring-e2e    scripts/respring-e2e.sh
  step bridge-e2e      scripts/bridge-e2e.sh
  step ui-smoke        scripts/ui-smoke-test.sh
fi

finish

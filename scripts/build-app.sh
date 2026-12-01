#!/bin/sh
# Builds "build/Dynject Workbench.app" (release). Signed ad-hoc by default; set SIGN_IDENTITY to a codesigning
# identity (e.g. "Developer ID Application: Your Name (TEAMID)" or "Apple Development: …") to sign with your own.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONFIG=${CONFIG:-release}
APP="$ROOT/build/Dynject Workbench.app"
SIGN_IDENTITY=${SIGN_IDENTITY:--}
# A real identity gets a secure timestamp; ad-hoc signatures can't have one.
if [ "$SIGN_IDENTITY" = "-" ]; then TS=--timestamp=none; else TS=--timestamp; fi

cd "$ROOT"
swift build -c "$CONFIG" --product DynjectWorkbench
swift build -c "$CONFIG" --product dw
BINDIR=$(swift build -c "$CONFIG" --show-bin-path)
BIN=$BINDIR/DynjectWorkbench

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DynjectWorkbench"
SPARKLE_FRAMEWORK="$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
[ -d "$SPARKLE_FRAMEWORK" ] || { echo "Sparkle framework missing: $SPARKLE_FRAMEWORK" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"
# The dw CLI, which Safe Mode's "Install Watcher" copies to ~/Library/Application Support/Dynject Workbench/bin.
cp "$BINDIR/dw" "$APP/Contents/MacOS/dw"
# The tweak SDK `dw new` vendors into new tweak folders (it looks in ../Resources/TweakSDK next to itself).
mkdir -p "$APP/Contents/Resources/TweakSDK"
cp "$ROOT"/TweakSDK/include/*.h "$ROOT/TweakSDK/DynjectHook.m" "$ROOT/TweakSDK/DynjectBridge.m" "$APP/Contents/Resources/TweakSDK/"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -n "${WORKBENCH_UPDATE_FEED_URL:-}" ] || [ -n "${WORKBENCH_UPDATE_PUBLIC_KEY:-}" ]; then
  [ -n "${WORKBENCH_UPDATE_FEED_URL:-}" ] && [ -n "${WORKBENCH_UPDATE_PUBLIC_KEY:-}" ] || {
    echo 'both WORKBENCH_UPDATE_FEED_URL and WORKBENCH_UPDATE_PUBLIC_KEY are required' >&2; exit 1;
  }
  case "$WORKBENCH_UPDATE_FEED_URL" in
    https://*) ;;
    http://127.0.0.1:*|http://localhost:*)
      [ "${WORKBENCH_UPDATE_ALLOW_LOCALHOST:-}" = 1 ] || {
        echo 'localhost update feeds require WORKBENCH_UPDATE_ALLOW_LOCALHOST=1' >&2; exit 1;
      }
      ;;
    *) echo 'the update feed must use HTTPS' >&2; exit 1 ;;
  esac
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $WORKBENCH_UPDATE_FEED_URL" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $WORKBENCH_UPDATE_PUBLIC_KEY" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :SUEnableAutomaticChecks bool false' "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :SUAllowsAutomaticUpdates bool false' "$APP/Contents/Info.plist"
  case "$WORKBENCH_UPDATE_FEED_URL" in
    http://127.0.0.1:*|http://localhost:*)
      /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity dict' "$APP/Contents/Info.plist"
      /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true' "$APP/Contents/Info.plist"
      ;;
  esac
fi
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Signature with the hardened runtime. No entitlements: not sandboxed, because the app has to
# read /opt/dynject, run ps/lsof/launchctl, and hand protected writes to osascript.
# Nested code first: the bundle's signature seals the already-signed dw.
codesign --force --sign "$SIGN_IDENTITY" --options runtime "$TS" --identifier local.dynject.dw "$APP/Contents/MacOS/dw"
codesign --force --sign "$SIGN_IDENTITY" --options runtime "$TS" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"

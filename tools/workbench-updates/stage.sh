#!/bin/sh
# stage a signed app archive and signed feed locally; never publishes them.
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SPARKLE="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
PUBLIC_KEY_FILE="$ROOT/tools/workbench-updates/public.key"
FEED_URL='https://raw.githubusercontent.com/Nininunz/dynject-workbench/main/updates/appcast.xml'
RELEASE_URL='https://github.com/Nininunz/dynject-workbench/releases/download'
ACCOUNT='dynject-workbench'

cd "$ROOT"
if [ ! -x "$SPARKLE/generate_keys" ]; then
  swift build -c release --product DynjectWorkbench
fi
PUBLIC_KEY=$(cat "$PUBLIC_KEY_FILE")
[ -n "$PUBLIC_KEY" ] || { echo 'workbench public key is empty' >&2; exit 1; }
KEYCHAIN_PUBLIC_KEY=$("$SPARKLE/generate_keys" --account "$ACCOUNT" -p)
[ "$KEYCHAIN_PUBLIC_KEY" = "$PUBLIC_KEY" ] || {
  echo 'workbench signing key does not match the pinned public key' >&2; exit 1;
}
if [ -n "${WORKBENCH_NOTARY_PROFILE:-}" ] && [ "${SIGN_IDENTITY:--}" = '-' ]; then
  echo 'notarization requires a Developer ID SIGN_IDENTITY' >&2; exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)
case "$VERSION" in *[!0-9.]*|'') echo 'invalid workbench version' >&2; exit 1;; esac
case "$BUILD" in *[!0-9]*|'') echo 'invalid workbench build number' >&2; exit 1;; esac
[ -z "$(git status --porcelain)" ] || { echo 'stage requires a clean checkout' >&2; exit 1; }
if git show-ref --verify --quiet "refs/tags/v$VERSION"; then
  echo "version v$VERSION is already tagged; do not rebuild a published version" >&2
  exit 1
fi
OUT="$ROOT/build/workbench-update-stage/v$VERSION"
[ ! -e "$OUT" ] || { echo "stage already exists: $OUT" >&2; exit 1; }

# the ui smoke test is the only check that drives the built app, and ci does not run it. 0.1.30 shipped with a
# sidebar that showed no selection because nothing looked. it runs here, before anything is signed or uploaded.
if [ "${WORKBENCH_SKIP_SMOKE:-}" = 1 ]; then
  echo 'warning: WORKBENCH_SKIP_SMOKE=1: staging without the ui smoke test' >&2
else
  ./scripts/ui-smoke-test.sh || { echo 'ui smoke test failed; nothing was staged' >&2; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo 'the ui smoke test left changes in the checkout' >&2; exit 1; }
fi
mkdir -p "$(dirname "$OUT")"
STAGE=$(mktemp -d "$ROOT/build/workbench-update-stage/.staging.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT HUP INT TERM

WORKBENCH_UPDATE_FEED_URL="$FEED_URL" \
WORKBENCH_UPDATE_PUBLIC_KEY="$PUBLIC_KEY" \
  ./scripts/build-app.sh
APP="$ROOT/build/Dynject Workbench.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$APP/Contents/Info.plist")" = "$FEED_URL" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")" = "$PUBLIC_KEY" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :SURequireSignedFeed' "$APP/Contents/Info.plist")" = true ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :SUVerifyUpdateBeforeExtraction' "$APP/Contents/Info.plist")" = true ]
"$APP/Contents/MacOS/dw" --version | head -1 | grep -Fx "dynject-workbench $VERSION" >/dev/null

ARCHIVE="$STAGE/Dynject-Workbench-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
if [ -n "${WORKBENCH_NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$ARCHIVE" --keychain-profile "$WORKBENCH_NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  rm "$ARCHIVE"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
fi
"$SPARKLE/generate_appcast" --account "$ACCOUNT" --maximum-deltas 0 \
  --maximum-versions 0 --download-url-prefix "$RELEASE_URL/v$VERSION/" \
  -o "$STAGE/appcast.xml" "$STAGE"
FEED="$STAGE/appcast.xml"
xmllint --noout "$FEED"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$FEED"

SIGNATURE=$(python3 "$ROOT/tools/workbench-updates/verify-feed.py" "$FEED" "$VERSION" "$BUILD" "$RELEASE_URL/v$VERSION/$(basename "$ARCHIVE")")
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$SIGNATURE"
mv "$STAGE" "$OUT"
trap - EXIT HUP INT TERM
echo "OK: staged signed Workbench $VERSION (build $BUILD) at $OUT"
echo "feed: $FEED_URL"
echo "archive URL after publication: $RELEASE_URL/v$VERSION/$(basename "$ARCHIVE")"

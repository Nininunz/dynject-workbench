#!/bin/sh
# after the release archive is public, copy its verified signed feed into the repo.
# this does not commit or push the feed.
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SPARKLE="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
ACCOUNT='dynject-workbench'
[ "$#" -eq 1 ] || { echo 'usage: activate-feed.sh VERSION' >&2; exit 1; }
VERSION=$1
case "$VERSION" in *[!0-9.]*|'') echo 'invalid version' >&2; exit 1;; esac

cd "$ROOT"
if [ ! -x "$SPARKLE/sign_update" ]; then
  swift build -c release --product DynjectWorkbench
fi
[ -z "$(git status --porcelain)" ] || { echo 'activation requires a clean checkout' >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" = "$VERSION" ] || {
  echo 'source version differs from staged release' >&2; exit 1;
}
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)
STAGE="$ROOT/build/workbench-update-stage/v$VERSION"
ARCHIVE="$STAGE/Dynject-Workbench-$VERSION.zip"
FEED="$STAGE/appcast.xml"
[ -f "$ARCHIVE" ] && [ -f "$FEED" ] || { echo 'staged release files missing' >&2; exit 1; }
URL="https://github.com/Nininunz/dynject-workbench/releases/download/v$VERSION/$(basename "$ARCHIVE")"
SIGNATURE=$(python3 "$ROOT/tools/workbench-updates/verify-feed.py" "$FEED" "$VERSION" "$BUILD" "$URL")
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$FEED"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$SIGNATURE"

EXTRACT=$(mktemp -d "$ROOT/build/.workbench-release-extract.XXXXXX")
trap 'rm -rf "$EXTRACT"' EXIT HUP INT TERM
ditto -x -k "$ARCHIVE" "$EXTRACT"
APP="$EXTRACT/Dynject Workbench.app"
codesign --verify --deep --strict "$APP"
codesign -dv --verbose=4 "$APP" 2>&1 | grep -q '^Authority=Developer ID Application:' || {
  echo 'release archive is not signed with Developer ID' >&2; exit 1;
}
xcrun stapler validate "$APP"

DOWNLOAD=$(mktemp "$ROOT/build/.workbench-release-download.XXXXXX")
trap 'rm -f "$DOWNLOAD"; rm -rf "$EXTRACT"' EXIT HUP INT TERM
curl --fail --location --proto '=https' --proto-redir '=https' --max-time 120 \
  --output "$DOWNLOAD" "$URL"
cmp -s "$DOWNLOAD" "$ARCHIVE" || { echo 'published archive differs from signed local archive' >&2; exit 1; }
cp "$FEED" "$ROOT/updates/appcast.xml"
echo "OK: production feed now advertises Workbench $VERSION; review, commit, and push this feed change"

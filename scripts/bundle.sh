#!/usr/bin/env bash
# Builds ClaudeNook.app (universal, ad-hoc signed) into dist/, zips it and makes a .dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

# On a release tag (v1.2.3) CI passes the version through GITHUB_REF_NAME.
TAG="${GITHUB_REF_NAME:-}"
if [[ "$TAG" =~ ^v[0-9] ]]; then VERSION="${VERSION:-${TAG#v}}"; fi
VERSION="${VERSION:-0.2.3}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP="dist/ClaudeNook.app"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/ClaudeNook"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeNook"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
swift scripts/make-icon.swift "$APP/Contents/Resources/AppIcon.icns"

codesign --force --deep --sign - "$APP"
ditto -c -k --keepParent "$APP" dist/ClaudeNook.zip

# Drag-to-install disk image: the app next to a link to /Applications.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "ClaudeNook" -srcfolder "$STAGE" -ov -format UDZO dist/ClaudeNook.dmg
rm -rf "$STAGE"
echo "$VERSION" > dist/version.txt
echo "Built $APP, dist/ClaudeNook.zip and dist/ClaudeNook.dmg"

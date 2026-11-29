#!/usr/bin/env bash
# Builds a universal (arm64 + x86_64) release Helmtray.app and packs it into a drag-to-install .dmg.
#
# Usage: scripts/make-dmg.sh [version]
#   scripts/make-dmg.sh          → version from `git describe --tags`
#   scripts/make-dmg.sh 0.1.0    → dist/Helmtray-0.1.0.dmg
#
# Output: dist/Helmtray-<version>.dmg and dist/Helmtray-<version>.dmg.sha256
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${1:-${HELMTRAY_VERSION:-$(git describe --tags --always 2>/dev/null || echo 0.0.0)}}"
VERSION="${VERSION#v}"
DIST="$ROOT/dist"
DMG="$DIST/Helmtray-$VERSION.dmg"

UNIVERSAL=1 HELMTRAY_VERSION="$VERSION" scripts/bundle-app.sh release dist

APP="$DIST/Helmtray.app"
lipo -info "$APP/Contents/MacOS/Helmtray"
codesign --verify --deep --strict "$APP"

# Stage the volume: the app plus an /Applications shortcut to drag it onto.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
echo "▸ hdiutil create $DMG"
hdiutil create -volname "Helmtray" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "✓ $DMG"
cat "$DMG.sha256"

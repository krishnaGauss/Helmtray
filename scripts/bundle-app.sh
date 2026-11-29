#!/usr/bin/env bash
# Builds Helmtray and wraps the binary in Helmtray.app so UNUserNotificationCenter works natively
# (it needs a real bundle with an identifier; under bare `swift run` Helmtray uses floating cards).
#
# Usage: scripts/bundle-app.sh [debug|release] [output-dir]
#   scripts/bundle-app.sh                 → .build/debug, ./build/Helmtray.app
#   scripts/bundle-app.sh release dist    → .build/release, ./dist/Helmtray.app
set -euo pipefail

CONFIG="${1:-debug}"
OUT_DIR="${2:-build}"
case "$CONFIG" in debug|release) ;; *) echo "usage: $0 [debug|release] [output-dir]" >&2; exit 64 ;; esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "▸ swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BINARY="$BIN_DIR/Helmtray"
[[ -x "$BINARY" ]] || { echo "error: $BINARY not found" >&2; exit 1; }

VERSION="$(git describe --tags --always 2>/dev/null || echo 0.0.0)"
APP="$ROOT/$OUT_DIR/Helmtray.app"
CONTENTS="$APP/Contents"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BINARY" "$CONTENTS/MacOS/Helmtray"

# SwiftPM resource bundle (models.json). Bundle.module looks next to the executable and in Resources.
if [[ -d "$BIN_DIR/Helmtray_Helmtray.bundle" ]]; then
  cp -R "$BIN_DIR/Helmtray_Helmtray.bundle" "$CONTENTS/Resources/"
  ln -s "../Resources/Helmtray_Helmtray.bundle" "$CONTENTS/MacOS/Helmtray_Helmtray.bundle"
fi

# App icon (ship's wheel), rendered by scripts/render-assets.sh.
if [[ -f "$ROOT/Assets/AppIcon.icns" ]]; then
  cp "$ROOT/Assets/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.helmtray.app</string>
  <key>CFBundleName</key><string>Helmtray</string>
  <key>CFBundleDisplayName</key><string>Helmtray</string>
  <key>CFBundleExecutable</key><string>Helmtray</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION#v}</string>
  <key>CFBundleVersion</key><string>${VERSION#v}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Helmtray</string>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS/Info.plist" >/dev/null
# Ad-hoc signature: notifications and Gatekeeper-on-this-Mac need a signed bundle.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc codesign failed; notifications may not register" >&2

echo "✓ $APP"
echo "  open \"$APP\""

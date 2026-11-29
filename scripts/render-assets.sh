#!/usr/bin/env bash
# Renders the README screenshots, GitHub banner and app icon from the real SwiftUI views
# (demo data only) into docs/images/, and builds Assets/AppIcon.icns.
#
# Usage: scripts/render-assets.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

rm -rf build/AppIcon.iconset
mkdir -p docs/images Assets build
HELMTRAY_RENDER_ASSETS=1 swift test --filter ReadmeAssetTests

iconutil -c icns build/AppIcon.iconset -o Assets/AppIcon.icns

# README banner (2x, JPEG keeps it light) and GitHub social preview (1280×640, must be < 1 MB).
sips -s format jpeg -s formatOptions 88 docs/images/banner.png --out docs/images/banner.jpg >/dev/null
sips -s format jpeg -s formatOptions 82 -z 640 1280 docs/images/banner.png --out docs/images/social-preview.jpg >/dev/null
rm docs/images/banner.png
echo "✓ docs/images/*.png, banner.jpg, social-preview.jpg"
echo "✓ Assets/AppIcon.icns"

#!/usr/bin/env bash
# Regenerates Resources/AppIcon.icns (Night) and Resources/AppIcon-Daylight-1024.png.
# The app's real icon is the Icon Composer document Resources/AppIcon.icon, compiled by
# build-app.sh; this .icns is the fallback when actool (Xcode) isn't available and the
# icon shown on the DMG.
# Usage: Scripts/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

swift Scripts/make-icon.swift "$TMP/AppIcon.iconset" night
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns

swift Scripts/make-icon.swift "$TMP/Daylight.iconset" daylight
cp "$TMP/Daylight.iconset/icon_512x512@2x.png" Resources/AppIcon-Daylight-1024.png

echo "Wrote Resources/AppIcon.icns and Resources/AppIcon-Daylight-1024.png"

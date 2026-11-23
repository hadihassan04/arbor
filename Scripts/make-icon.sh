#!/usr/bin/env bash
# Regenerates Resources/AppIcon.icns (Night, the default) and
# Resources/AppIcon-Daylight-1024.png (light-mode artwork, kept for a future
# Icon Composer .icon that switches with the system appearance).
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

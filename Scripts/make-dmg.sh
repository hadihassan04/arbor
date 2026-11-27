#!/usr/bin/env bash
# Builds a universal Arbor.app and packs it into build/Arbor-<version>.dmg with the
# branded install window (Resources/dmg). Needs Google Chrome (to render the background)
# and dmgbuild (installed into .build/dmgvenv on first run).
# Usage: Scripts/make-dmg.sh [--skip-build]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DMG="build/Arbor-$VERSION.dmg"
WORK="build/dmg"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# Release builds are ad-hoc signed unless a Developer ID is given: an Apple Development
# certificate only works on its own machines and carries the developer's email.
if [ "${1:-}" != "--skip-build" ]; then
  ARBOR_SIGN_IDENTITY="${ARBOR_SIGN_IDENTITY:--}" Scripts/build-app.sh release --universal
fi
lipo -archs build/Arbor.app/Contents/MacOS/Arbor

# Background: 1x and 2x renders joined into one HiDPI TIFF.
rm -rf "$WORK"; mkdir -p "$WORK"
for S in 1 2; do
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --window-size=2400,1500 \
    --force-device-scale-factor=$S --virtual-time-budget=2000 \
    --screenshot="$WORK/bg@${S}x.png" "file://$ROOT/Resources/dmg/background.html?v=$VERSION" 2>/dev/null
done
tiffutil -cathidpicheck "$WORK/bg@1x.png" "$WORK/bg@2x.png" -out "$WORK/background.tiff" >/dev/null

if [ ! -x .build/dmgvenv/bin/dmgbuild ]; then
  python3 -m venv .build/dmgvenv && .build/dmgvenv/bin/pip -q install dmgbuild
fi
rm -f "$DMG"
.build/dmgvenv/bin/dmgbuild -s Resources/dmg/settings.py \
  -D app=build/Arbor.app -D background="$WORK/background.tiff" -D icon=Resources/AppIcon.icns \
  "Arbor" "$DMG"
shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "Built $DMG ($(du -h "$DMG" | cut -f1 | xargs))"

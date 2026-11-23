#!/usr/bin/env bash
# Builds Arbor.app without Xcode: swift build + hand-assembled bundle + ad-hoc signature.
# Usage: Scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product Arbor
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Arbor"
APP="build/Arbor.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Arbor"
# SwiftPM stamps the binary with SDK 15.0 (its deployment target), and macOS decides between the
# classic and the Liquid Glass look from that stamp. Re-stamp it with the real SDK version; the
# minimum OS stays 15.0, so glass code stays behind #available(macOS 26, *).
SDKVER="$(xcrun --show-sdk-version)"
vtool -set-build-version macos 15.0 "$SDKVER" -replace -output "$APP/Contents/MacOS/Arbor" "$APP/Contents/MacOS/Arbor"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Light-mode Dock icon, swapped in at runtime by AppIconSwitcher.
cp Resources/AppIcon-Daylight-1024.png "$APP/Contents/Resources/AppIcon-Daylight.png"
# Sign with a stable identity when available so macOS privacy grants (Full Disk
# Access, folder access) survive rebuilds; ad-hoc signatures change every build.
# Override with ARBOR_SIGN_IDENTITY="Developer ID Application: …" or "-" for ad-hoc.
IDENTITY="${ARBOR_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP" >/dev/null
[ "$IDENTITY" = "-" ] && echo "Signed ad-hoc" || echo "Signed with: $IDENTITY"
echo "Built $APP"

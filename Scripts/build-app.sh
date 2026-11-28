#!/usr/bin/env bash
# Builds Arbor.app without Xcode: swift build + hand-assembled bundle + ad-hoc signature.
# Usage: Scripts/build-app.sh [debug|release] [--universal]
#   --universal  builds arm64 and x86_64 separately and joins them with lipo (used for releases).
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
UNIVERSAL=0
[ "${2:-}" = "--universal" ] && UNIVERSAL=1
APP="build/Arbor.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$UNIVERSAL" = 1 ]; then
  SLICES=()
  for ARCH in arm64 x86_64; do
    swift build -c "$CONFIG" --product Arbor --triple "$ARCH-apple-macosx15.0"
    # Both triples can share one output folder, so copy each slice out before the next build.
    OUT="build/slices/$ARCH"; mkdir -p "$OUT"
    cp "$(swift build -c "$CONFIG" --triple "$ARCH-apple-macosx15.0" --show-bin-path)/Arbor" "$OUT/Arbor"
    SLICES+=("$OUT/Arbor")
  done
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/Arbor"
else
  swift build -c "$CONFIG" --product Arbor
  cp "$(swift build -c "$CONFIG" --show-bin-path)/Arbor" "$APP/Contents/MacOS/Arbor"
fi
# SwiftPM stamps the binary with SDK 15.0 (its deployment target), and macOS decides between the
# classic and the Liquid Glass look from that stamp. Re-stamp it with the real SDK version; the
# minimum OS stays 15.0, so glass code stays behind #available(macOS 26, *).
SDKVER="$(xcrun --show-sdk-version)"
vtool -set-build-version macos 15.0 "$SDKVER" -replace -output "$APP/Contents/MacOS/Arbor" "$APP/Contents/MacOS/Arbor"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The icon is an Icon Composer document (Resources/AppIcon.icon): actool turns it into Assets.car,
# which macOS 26 draws with Liquid Glass in light, dark, clear and tinted, plus an AppIcon.icns
# for older systems. actool ships with Xcode; without it the prebuilt Night .icns is used.
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "build/icon-partial.plist" >/dev/null
else
  echo "actool not found (needs Xcode): using the static Resources/AppIcon.icns"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/"
fi
# Sign with a stable identity when available so macOS privacy grants (Full Disk
# Access, folder access) survive rebuilds; ad-hoc signatures change every build.
# Override with ARBOR_SIGN_IDENTITY="Developer ID Application: …" or "-" for ad-hoc.
IDENTITY="${ARBOR_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP" >/dev/null
[ "$IDENTITY" = "-" ] && echo "Signed ad-hoc" || echo "Signed with: $IDENTITY"
echo "Built $APP"

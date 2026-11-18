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
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP" >/dev/null
echo "Built $APP"

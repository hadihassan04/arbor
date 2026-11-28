#!/usr/bin/env bash
# Publishes the version in Resources/Info.plist as a GitHub release that installed copies of
# Arbor pick up on their own (see Sources/Arbor/Updater.swift). Builds the DMG, zips the same
# Arbor.app as Arbor-<version>.zip (the file the updater downloads), and attaches both.
# Usage: Scripts/release.sh [--skip-build] [notes file]
#   Without a notes file, GitHub writes notes from the commits since the last release.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
SKIP=""
[ "${1:-}" = "--skip-build" ] && { SKIP="--skip-build"; shift; }
NOTES="${1:-}"

if gh release view "$TAG" >/dev/null 2>&1; then
  echo "Release $TAG already exists; bump CFBundleShortVersionString first." >&2; exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
  echo "Commit your changes first, so the tag matches what was built." >&2; exit 1
fi

Scripts/make-dmg.sh $SKIP
ZIP="build/Arbor-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the code signature and extended attributes intact; zip(1) would not.
ditto -c -k --sequesterRsrc --keepParent build/Arbor.app "$ZIP"
BUILT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/Arbor.app/Contents/Info.plist)"
[ "$BUILT" = "$VERSION" ] || { echo "build/Arbor.app is $BUILT, expected $VERSION" >&2; exit 1; }

git push origin HEAD
if [ -n "$NOTES" ]; then NOTE_ARGS=(--notes-file "$NOTES"); else NOTE_ARGS=(--generate-notes); fi
gh release create "$TAG" "$ZIP" "build/Arbor-$VERSION.dmg" \
  --target "$(git rev-parse HEAD)" --title "Arbor $VERSION" "${NOTE_ARGS[@]}"
echo "Released $TAG"

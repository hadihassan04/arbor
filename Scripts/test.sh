#!/usr/bin/env bash
# Runs swift-testing tests with Command Line Tools only (no Xcode).
# Usage: Scripts/test.sh [extra swift test args, e.g. --scratch-path .build-x]
set -euo pipefail
CLT=/Library/Developer/CommandLineTools/Library/Developer
FW="$CLT/Frameworks"
LIB="$CLT/usr/lib"
exec swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
  -Xswiftc -F -Xswiftc "$FW" \
  -Xlinker -F -Xlinker "$FW" \
  -Xlinker -rpath -Xlinker "$FW" \
  -Xlinker -rpath -Xlinker "$LIB" \
  "$@"

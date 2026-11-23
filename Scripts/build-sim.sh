#!/bin/bash
# Build the app for the iOS Simulator and print only diagnostics.
# Usage: Scripts/build-sim.sh [Debug|Release]
set -o pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Debug}"
LOG=.build/build-sim.log
mkdir -p .build
xcodebuild build \
  -project "Director Mode.xcodeproj" -scheme "Director Mode" -configuration "$CONFIG" \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/DD CODE_SIGNING_ALLOWED=NO > "$LOG" 2>&1
STATUS=$?
grep -E "error:|warning:" "$LOG" | sed "s#$(pwd)/##" | sort -u | head -150
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" "$LOG" | tail -1
exit $STATUS

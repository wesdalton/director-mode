#!/bin/bash
# Boot a simulator, install the Debug build, launch with arguments, capture screenshots.
# Usage: Scripts/sim-run.sh <out-dir> <seconds-between-shots> <count> [launch args...]
set -e
cd "$(dirname "$0")/.."
OUT="$1"; INTERVAL="$2"; COUNT="$3"; shift 3
DEVICE=${SIM_DEVICE:-0761FC94-9A01-404E-92EF-21AD99041CF9}
APP=".build/DD/Build/Products/Debug-iphonesimulator/Director Mode.app"
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
xcrun simctl status_bar "$DEVICE" override --time "17:49" --batteryLevel 100 --cellularBars 4 2>/dev/null || true
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl launch "$DEVICE" "$BUNDLE" "$@" > /dev/null
mkdir -p "$OUT"
for i in $(seq 1 "$COUNT"); do
  sleep "$INTERVAL"
  xcrun simctl io "$DEVICE" screenshot --type=png "$OUT/shot-$(printf %02d $i).png" > /dev/null 2>&1
done
ls "$OUT"

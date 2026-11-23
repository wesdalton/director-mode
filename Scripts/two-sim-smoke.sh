#!/bin/bash
# Two-simulator live transport smoke test: Subject host on A, Photographer joiner (synthetic camera) on B.
# Optional: BACKGROUND_AT=<step> BACKGROUND_SECONDS=<n> sends the Subject app to the background mid-session.
set -e
cd "$(dirname "$0")/.."
A=${SIM_A:-0761FC94-9A01-404E-92EF-21AD99041CF9}
B=${SIM_B:-60F2D4E6-5A08-4C20-9B87-E83C8F94274E}
APP=".build/DD/Build/Products/Debug-iphonesimulator/Director Mode.app"
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")
OUT=.build/shots/live; rm -rf $OUT; mkdir -p $OUT
for D in $A $B; do
  xcrun simctl boot $D 2>/dev/null || true
  xcrun simctl bootstatus $D -b > /dev/null
  xcrun simctl status_bar $D override --time "17:49" --batteryLevel 100 2>/dev/null || true
  xcrun simctl uninstall $D $BUNDLE 2>/dev/null || true
  xcrun simctl install $D "$APP"
  xcrun simctl privacy $D grant photos-add $BUNDLE || true
done
xcrun simctl launch $A $BUNDLE -ProfileName Jess -AutoStart subject -WriteInvitation -LiveAutopilot -AutoExport > /dev/null
sleep 5
DATA=$(xcrun simctl get_app_container $A $BUNDLE data)
URL=$(cat "$DATA/Documents/debug-invitation.txt")
echo "invitation: ${URL:0:60}..."
xcrun simctl launch $B $BUNDLE -ProfileName Tom -JoinURL "$URL" -SyntheticCamera -LiveAutopilot > /dev/null
for i in $(seq 1 ${COUNT:-30}); do
  sleep ${INTERVAL:-3}
  if [ "$i" = "${BACKGROUND_AT:-0}" ]; then
    echo "backgrounding Subject for ${BACKGROUND_SECONDS:-6}s at step $i"
    xcrun simctl launch $A com.apple.Preferences > /dev/null
    sleep ${BACKGROUND_SECONDS:-6}
    xcrun simctl launch $A $BUNDLE > /dev/null
  fi
  xcrun simctl io $A screenshot --type=png $OUT/a-$(printf %02d $i).png > /dev/null 2>&1 &
  xcrun simctl io $B screenshot --type=png $OUT/b-$(printf %02d $i).png > /dev/null 2>&1 &
  wait
done
ls $OUT | wc -l

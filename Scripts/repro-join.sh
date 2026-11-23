#!/bin/bash
# Reproduce: Subject hosts on A; B joins via injected QR URL with the LIVE camera path (no synthetic camera).
set -e
cd "$(dirname "$0")/.."
A=${SIM_A:-0761FC94-9A01-404E-92EF-21AD99041CF9}
B=${SIM_B:-60F2D4E6-5A08-4C20-9B87-E83C8F94274E}
APP=".build/DD/Build/Products/Debug-iphonesimulator/Director Mode.app"
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")
OUT=.build/shots/repro; rm -rf $OUT; mkdir -p $OUT
MARK=$(date +%s)
for D in $A $B; do
  xcrun simctl boot $D 2>/dev/null || true
  xcrun simctl bootstatus $D -b > /dev/null
  xcrun simctl uninstall $D $BUNDLE 2>/dev/null || true
  xcrun simctl install $D "$APP"
  xcrun simctl privacy $D grant camera $BUNDLE || true
done
xcrun simctl launch $A $BUNDLE -ProfileName Jess -AutoStart subject -WriteInvitation > /dev/null
sleep 5
DATA=$(xcrun simctl get_app_container $A $BUNDLE data)
URL=$(cat "$DATA/Documents/debug-invitation.txt")
xcrun simctl launch --console-pty $B $BUNDLE -ProfileName Tom -JoinURL "$URL" > $OUT/b-console.txt 2>&1 &
for i in 1 2 3 4 5 6; do
  sleep 2
  xcrun simctl io $A screenshot --type=png $OUT/a-$i.png > /dev/null 2>&1 || true
  xcrun simctl io $B screenshot --type=png $OUT/b-$i.png > /dev/null 2>&1 || true
done
kill %1 2>/dev/null || true
echo "--- B console (tail)"; tail -40 $OUT/b-console.txt
echo "--- crash reports since start"
find ~/Library/Logs/DiagnosticReports -name 'Director*' -newermt "@$MARK" 2>/dev/null

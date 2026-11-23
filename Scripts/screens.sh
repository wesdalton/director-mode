set -e
Scripts/build-sim.sh | tail -1
D=0761FC94-9A01-404E-92EF-21AD99041CF9
APP=".build/DD/Build/Products/Debug-iphonesimulator/Director Mode.app"
B=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")
xcrun simctl boot $D 2>/dev/null || true
xcrun simctl bootstatus $D -b >/dev/null
xcrun simctl uninstall $D $B || true
xcrun simctl install $D "$APP"
OUT=.build/shots/screens; rm -rf $OUT; mkdir -p $OUT
shot() { name=$1; shift; xcrun simctl terminate $D $B 2>/dev/null || true; xcrun simctl launch $D $B "$@" >/dev/null; sleep 5; xcrun simctl io $D screenshot --type=png $OUT/$name.png >/dev/null 2>&1; }
shot 01-live-onboarding
shot 02-demo-home -DirectorDemo
shot 03-demo-start -DirectorDemo -DemoSheet start
shot 04-demo-join -DirectorDemo -DemoSheet join
shot 05-demo-history -DirectorDemo -DemoTab history
shot 06-demo-settings -DirectorDemo -DemoTab settings
shot 07-demo-gallery -DirectorDemo -DemoGallery
shot 08-demo-detail -DirectorDemo -DemoDetail
ls $OUT

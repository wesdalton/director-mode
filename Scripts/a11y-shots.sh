set -e
D=0761FC94-9A01-404E-92EF-21AD99041CF9
APP=".build/DD/Build/Products/Debug-iphonesimulator/Director Mode.app"
B=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")
xcrun simctl boot $D 2>/dev/null || true
xcrun simctl bootstatus $D -b >/dev/null
xcrun simctl shutdown 60F2D4E6-5A08-4C20-9B87-E83C8F94274E 2>/dev/null || true
xcrun simctl install $D "$APP"
xcrun simctl ui $D content_size accessibility-extra-extra-extra-large
OUT=.build/shots/a11y; rm -rf $OUT; mkdir -p $OUT
shot() { name=$1; wait=$2; shift 2; xcrun simctl terminate $D $B 2>/dev/null || true; xcrun simctl launch $D $B "$@" >/dev/null; sleep $wait; xcrun simctl io $D screenshot --type=png $OUT/$name.png >/dev/null 2>&1; }
shot 01-home 5 -DirectorDemo
shot 02-settings 5 -DirectorDemo -DemoTab settings
shot 03-gallery 6 -DirectorDemo -DemoGallery
xcrun simctl terminate $D $B 2>/dev/null || true
xcrun simctl launch $D $B -DirectorDemo -DemoStart subject -DemoAutoplay >/dev/null
for i in $(seq 1 14); do sleep 2.5; xcrun simctl io $D screenshot --type=png $OUT/s-$(printf %02d $i).png >/dev/null 2>&1; done
xcrun simctl ui $D content_size large
ls $OUT | wc -l

#!/bin/bash
# Jen napodobený objektiv: spočítá vyrenderovanou scénu v aplikaci a vyfotí jeho ovládání.
set -euo pipefail
mkdir -p shots
APP=com.example.rawlog
xcodegen generate
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
all = [d for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds]
phones = [d for d in all if d["name"].startswith("iPhone") and "Pro" in d["name"] and "Max" not in d["name"]]
print((phones or all)[-1]["udid"])')
xcrun simctl boot "$DEVICE" &
xcodebuild -project RawLog.xcodeproj -scheme RawLog -configuration Release -sdk iphonesimulator \
  -destination "id=$DEVICE" -derivedDataPath build CODE_SIGNING_ALLOWED=NO build | grep -E "error|BUILD" || true
test -d build/Build/Products/Release-iphonesimulator/RawLog.app
wait
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" build/Build/Products/Release-iphonesimulator/RawLog.app
xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo landscape > /dev/null
sleep 5
DATA=$(xcrun simctl get_app_container "$DEVICE" $APP data)
mkdir -p "$DATA/Documents"
cp Tests/objektiv/*.mov "$DATA/Documents/"

xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo objektiv > /dev/null
# Mac s Intelem počítá sítě pomaleji.
for _ in $(seq 1500); do grep -q "KONEC ZKOUŠKY" "$DATA/Documents/objektiv.txt" 2>/dev/null && break; sleep 1; done
cat "$DATA/Documents/objektiv.txt" || true
cp "$DATA/Documents/objektiv.txt" "$DATA"/Documents/vysledky/* shots/ || true

for name in landscape-lens landscape-ana-lens; do
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  sleep 14
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done
for shot in "landscape-lensplayer:Objektiv" "portrait-lensplayer:Objektiv" "portrait-ana-lensplayer:Vzhled" "portrait-lensplayer:Barvy" "landscape-lensplayer:Střih"; do
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "${shot%%:*}" -galleryTool "${shot#*:}" -galleryLook Rec.709 > /dev/null
  sleep 22
  xcrun simctl io "$DEVICE" screenshot "shots/${shot%%:*}-${shot#*:}.png"
done
xcrun simctl spawn "$DEVICE" log show --last 6m --style compact --predicate 'eventMessage CONTAINS "RawLog"' > shots/log.txt || true
find ~/Library/Logs/DiagnosticReports -name "RawLog*" -exec cp {} shots/ \; 2>/dev/null || true
ls -l shots

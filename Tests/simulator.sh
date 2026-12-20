#!/bin/bash
# Spustí aplikaci v simulátoru s umělým RAW obrazem, vyfotí obrazovky a natočí klipy.
set -euo pipefail
mkdir -p shots
APP=com.example.rawlog

xcodegen generate
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
all = [d for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds]
phones = [d for d in all if d["name"].startswith("iPhone") and "Pro" in d["name"] and "Max" not in d["name"]]
print((phones or all)[-1]["udid"])')
xcrun simctl list devices | grep "$DEVICE"
# Simulátor startuje, zatímco se aplikace překládá.
xcrun simctl boot "$DEVICE" &
xcodebuild -project RawLog.xcodeproj -scheme RawLog -configuration Release -sdk iphonesimulator \
  -destination "id=$DEVICE" -derivedDataPath build CODE_SIGNING_ALLOWED=NO build | grep -E "error|warning: |BUILD" || true
test -d build/Build/Products/Release-iphonesimulator/RawLog.app
wait
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" build/Build/Products/Release-iphonesimulator/RawLog.app
DATA=$(xcrun simctl get_app_container "$DEVICE" $APP data)

# Počká, až se v souboru objeví daný text, nejdéle zadaný počet sekund.
wait_for() {
  for _ in $(seq "$3"); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done
  echo "Nedočkal jsem se: $2"; return 1
}

for name in landscape landscape-guide landscape-presets landscape-focus landscape-clean log portrait portrait-presets portrait-focus portrait-clean; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 5 # doběhne otočení obrazovky a první vyvolané snímky
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done

for name in record record-appleLog record-portrait; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 9
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Teplota telefonu" 60 || true
  cp "$DATA/Documents/RawLog-diagnostika.txt" "shots/$name.txt" || true
  cat "shots/$name.txt" || true
done
xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo portrait-library > /dev/null
sleep 8
xcrun simctl io "$DEVICE" screenshot shots/library.png
cp "$DATA"/Documents/*.mov shots/ || true

# Export všemi způsoby, výsledky se porovnávají se známou scénou.
xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo export > /dev/null
wait_for "$DATA/Documents/export.txt" "KONEC EXPORTU" 240 || true
cat "$DATA/Documents/export.txt" || true
mkdir -p shots/export
cp "$DATA/Documents/export.txt" "$DATA"/Documents/export/* shots/export/ || true

for name in landscape-player portrait-player landscape-exportsheet portrait-exportsheet; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 3
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done
xcrun simctl spawn "$DEVICE" log show --last 3m --style compact \
  --predicate 'eventMessage CONTAINS "RawLog prehravac"' | tee shots/player.txt || true
find ~/Library/Logs/DiagnosticReports -name "RawLog*" -exec cp {} shots/ \; 2>/dev/null || true
ls -l shots

# Ovládání prstem: zavírání lišty a podržení tlačítka.
set +e
xcodebuild test -project RawLog.xcodeproj -scheme RawLog -destination "id=$DEVICE" -derivedDataPath build \
  CODE_SIGN_IDENTITY=- 2>&1 | tee shots/uitest.log | grep -E "error:|Test Case|TEST"
exit "${PIPESTATUS[0]}"

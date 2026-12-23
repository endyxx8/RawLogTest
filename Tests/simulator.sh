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

for name in landscape landscape-guide landscape-presets landscape-focus landscape-clean landscape-look log film film8 landscape-waveform landscape-parade landscape-vectorscope portrait-waveform landscape-greycard portrait portrait-presets portrait-focus portrait-clean portrait-look landscape-shot portrait-shot landscape-board portrait-shotlist landscape-anamorphic portrait-anamorphic landscape-zones; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 5 # doběhne otočení obrazovky a první vyvolané snímky
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done

# Kalibrace objektivu na umělé bílé zdi, změří se sama po spuštění.
for name in landscape-calibration portrait-calibration; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 12
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done

for name in record record-appleLog record-portrait record-film record-anamorphic; do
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
# Data gyroskopu pro Gyroflow: hlavička a první řádky.
cp "$DATA"/Documents/*.gcsv shots/ || true
for f in shots/*.gcsv; do [ -e "$f" ] && { echo "$f: $(wc -l < "$f") řádků"; head -16 "$f"; }; done

# Export všemi způsoby, výsledky se porovnávají se známou scénou.
xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo export > /dev/null
wait_for "$DATA/Documents/export.txt" "KONEC EXPORTU" 240 || true
cat "$DATA/Documents/export.txt" || true
mkdir -p shots/export
cp "$DATA/Documents/export.txt" "$DATA"/Documents/export/* shots/export/ || true

# Pád uprostřed natáčení: po dalším spuštění musí být klip v galerii a čitelný.
mkdir -p shots/crash
BEFORE=$(ls "$DATA"/Documents/*.mov | wc -l)
xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo crash > /dev/null
for _ in $(seq 60); do
  sleep 1
  xcrun simctl spawn "$DEVICE" launchctl list | grep "$APP" > /dev/null || break
done
NEWEST=$(ls "$DATA"/Documents/*.mov | tail -1)
echo "Klipů před pádem $BEFORE, po pádu $(ls "$DATA"/Documents/*.mov | wc -l)"
cp "$NEWEST" shots/crash/po-padu.mov || true
cp "${NEWEST%.mov}.gcsv" shots/crash/po-padu.gcsv || true
rm -f "$DATA/Documents/RawLog-diagnostika.txt"
xcrun simctl launch "$DEVICE" $APP -demo landscape > /dev/null
wait_for "$DATA/Documents/RawLog-diagnostika.txt" "ZÁCHRANA" 40 || true
sleep 4
xcrun simctl io "$DEVICE" screenshot shots/crash/po-spusteni.png
cp "$DATA/Documents/RawLog-diagnostika.txt" shots/crash/ || true
cp "$NEWEST" shots/crash/zachraneny.mov || true
grep -A3 "ZÁCHRANA" shots/crash/RawLog-diagnostika.txt || true

for name in landscape-ghost portrait-ghost landscape-player portrait-player landscape-exportsheet portrait-exportsheet; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "$name" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 3
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
done
# Filmové vzhledy v galerii, argument nahrazuje naposledy vybraný vzhled.
for shot in "landscape-player:Matrix" "portrait-player:Kmotr" "landscape-player:Vegas 2049" "portrait-player:Jurský park" "portrait-exportsheet:Vlog"; do
  rm -f "$DATA/Documents/RawLog-diagnostika.txt"
  xcrun simctl launch --terminate-running-process "$DEVICE" $APP -demo "${shot%%:*}" -galleryLook "${shot#*:}" > /dev/null
  wait_for "$DATA/Documents/RawLog-diagnostika.txt" "Kodeky" 40 || true
  sleep 4
  xcrun simctl io "$DEVICE" screenshot "shots/vzhled-${shot#*:}.png"
done
xcrun simctl spawn "$DEVICE" log show --last 3m --style compact \
  --predicate 'eventMessage CONTAINS "RawLog prehravac"' | tee shots/player.txt || true
find ~/Library/Logs/DiagnosticReports -name "RawLog*" -exec cp {} shots/ \; 2>/dev/null || true
ls -l shots

# Ovládání prstem: zavírání lišty a podržení tlačítka.
set +e
xcodebuild test -project RawLog.xcodeproj -scheme RawLog -destination "id=$DEVICE" -derivedDataPath build \
  CODE_SIGN_IDENTITY=- 2>&1 | tee shots/uitest.log | grep -E "error:|Test Case|TEST"
RESULT="${PIPESTATUS[0]}"
cp /tmp/rawlog-*.png shots/
exit "$RESULT"

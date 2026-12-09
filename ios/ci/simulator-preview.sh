#!/bin/bash
# Runs the real Glasswave server on the CI Mac, points the app in the iOS Simulator at it,
# lets it download and save test songs, and takes screenshots of each tab.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/screenshots"; mkdir -p "$OUT"
WORK=$(mktemp -d)

# --- test media + server
brew install ffmpeg >/dev/null
pip3 install --break-system-packages -q yt-dlp 2>/dev/null || pip3 install -q yt-dlp
mkdir -p "$WORK/media"
ffmpeg -loglevel error -f lavfi -i "sine=frequency=440:duration=95" -metadata title="Neon Coast" -metadata artist="Saint Ludo" "$WORK/media/neon.mp3"
ffmpeg -loglevel error -f lavfi -i "sine=frequency=550:duration=184" "$WORK/media/tide.mp3"
ffmpeg -loglevel error -f lavfi -i "sine=frequency=330:duration=201" "$WORK/media/moons.mp3"
printf '<html><head><title>Night Drive</title></head><body><audio src="neon.mp3"></audio><audio src="tide.mp3"></audio><audio src="moons.mp3"></audio></body></html>' > "$WORK/media/set.html"
(cd "$WORK/media" && python3 -m http.server 9911 >/dev/null 2>&1 &)
(cd ../server && HOME="$WORK" python3 -m glasswave.server --port 8765 >"$WORK/server.log" 2>&1 &)
sleep 3
TOKEN=$(python3 -c "import json;print(json.load(open('$WORK/.config/glasswave/config.json'))['token'])")
curl -fsS -XPOST localhost:8765/api/jobs -d '{"url":"http://127.0.0.1:9911/set.html","format":"m4a"}' >/dev/null
curl -fsS -XPOST localhost:8765/api/jobs -d '{"url":"http://127.0.0.1:9911/neon.mp3","format":"m4a"}' >/dev/null
curl -fsS -XPOST localhost:8765/api/jobs -d '{"url":"https://example.invalid/track/91","format":"m4a"}' >/dev/null

# --- simulator
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[x for rt,v in d.items() if "iOS" in rt for x in v if x["name"].startswith("iPhone") and "Pro" in x["name"] and "Max" not in x["name"]]
print(c[-1]["udid"])')
echo "Simulator: $UDID"
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcodebuild -project Glasswave.xcodeproj -scheme Glasswave -configuration Debug -sdk iphonesimulator \
  -destination "id=$UDID" -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO build -quiet
APP=build-sim/Build/Products/Debug-iphonesimulator/Glasswave.app
xcrun simctl install "$UDID" "$APP"
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 || true

BID=app.glasswave.ios
shot() { # tab name
  xcrun simctl terminate "$UDID" $BID 2>/dev/null || true
  xcrun simctl spawn "$UDID" defaults write $BID tab -int "$1"
  # launch arguments land in UserDefaults' argument domain, so they work even if defaults write doesn't
  xcrun simctl launch "$UDID" $BID -tab "$1" ${PAIR_ARGS:-} >/dev/null
  sleep "${3:-6}"
  xcrun simctl io "$UDID" screenshot "$OUT/$2.png"
}

# not paired yet
shot 0 01-not-paired 4
# pair, then let it download + save to the phone
xcrun simctl spawn "$UDID" defaults write $BID server.base -string "http://127.0.0.1:8765"
xcrun simctl spawn "$UDID" defaults write $BID server.token -string "$TOKEN"
PAIR_ARGS="-server.base http://127.0.0.1:8765 -server.token $TOKEN"
shot 0 02-downloads 20
shot 1 03-library 5
shot 2 04-settings 4
# "Share" path: a link sent through the glasswave:// URL scheme must reach the computer
JOBS_BEFORE=$(curl -fsS localhost:8765/api/state | python3 -c "import json,sys;print(len(json.load(sys.stdin)['jobs']))")
# (simctl openurl stops at an "Open in Glasswave?" alert, so debug builds take the link as a launch argument)
openlink() {
  xcrun simctl terminate "$UDID" $BID 2>/dev/null || true
  xcrun simctl launch "$UDID" $BID -tab 0 $PAIR_ARGS -debugOpenURL "$1" >/dev/null
}
openlink "glasswave://add?url=http%3A%2F%2F127.0.0.1%3A9911%2Fmoons.mp3%3Fshared%3D1"
sleep 8
JOBS_AFTER=$(curl -fsS localhost:8765/api/state | python3 -c "import json,sys;print(len(json.load(sys.stdin)['jobs']))")
echo "jobs before/after URL-scheme share: $JOBS_BEFORE -> $JOBS_AFTER"
xcrun simctl io "$UDID" screenshot "$OUT/04b-after-share.png"
xcrun simctl spawn "$UDID" log show --last 1m --style compact --predicate 'subsystem == "app.glasswave.ios"' 2>/dev/null | tail -20 || true
if [ "$JOBS_AFTER" -le "$JOBS_BEFORE" ]; then echo "URL-SCHEME-SHARE: FAILED"; SHARE_FAILED=1; fi
test -d "$APP/PlugIns/GlasswaveShare.appex" && echo "share extension embedded"
# On-phone download (no computer involved): SoundCloud link through the same URL scheme
openlink "glasswave://add?url=https%3A%2F%2Fsoundcloud.com%2Fforss%2Fflickermood"
sleep 25
xcrun simctl io "$UDID" screenshot "$OUT/04c-phone-download.png"
PAIR_ARGS="$PAIR_ARGS -previewPlayer YES"
shot 1 05-library-playing 5
PAIR_ARGS="$PAIR_ARGS -previewFullPlayer YES"
shot 1 06-now-playing 5
curl -fsS localhost:8765/api/state | python3 -m json.tool | head -60 > "$OUT/server-state.txt" || true
cp "$WORK/server.log" "$OUT/" || true
xcrun simctl spawn "$UDID" log show --last 3m --predicate 'process == "Glasswave"' --style compact 2>/dev/null | tail -80 > "$OUT/app.log" || true
ls -la "$OUT"

# Print small JPEG previews into the log (handy when artifacts can't be downloaded)
for f in "$OUT"/*.png; do
  n=$(basename "$f" .png)
  sips -Z 900 -s format jpeg -s formatOptions 72 "$f" --out "$WORK/$n.jpg" >/dev/null
  echo "IMG:$n:$(base64 -i "$WORK/$n.jpg" | tr -d '\n')"
done
echo "----- server state"; cat "$OUT/server-state.txt" || true
plutil -p "$APP/Info.plist" | grep -A4 CFBundleURLTypes || true
echo "----- app log"; grep -iE "error|fault|glasswave" "$OUT/app.log" | tail -30 || true

exit ${SHARE_FAILED:-0}

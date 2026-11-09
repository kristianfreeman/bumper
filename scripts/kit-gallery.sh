#!/usr/bin/env bash
# The component kit's gallery: every story's presets as each platform draws
# them — the Mac (in-process), an iPhone, an iPad and the Apple TV
# (simulators, headless: no Simulator window) — then one page of them all.
#
#   scripts/kit-gallery.sh                    # → build/kit-gallery/index.html
#   PLATFORMS="mac tv" scripts/kit-gallery.sh # some of them
#
# Each simulator runs the app with `-kitSnapshot -mock`: it draws every
# preset into Caches/kit and quits. Nothing signs in, nothing plays.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="${OUT:-build/kit-gallery}"
PLATFORMS="${PLATFORMS:-mac phone pad tv}"
BUNDLE=com.kristianfreeman.bumper
PHONE_SIM="${PHONE_SIM:-iPhone 18 Pro Max}"
PAD_SIM="${PAD_SIM:-iPad Pro 11-inch (M5)}"
TV_SIM="${TV_SIM:-Apple TV 4K (3rd generation)}"

rm -rf "$OUT"; mkdir -p "$OUT/img" "$OUT/logs"
started=$(date +%s)
say() { printf '[%3ds] %s\n' $(( $(date +%s) - started )) "$*"; }

# A simulator's UDID by its exact name (the TV's name is a prefix of "… (at 1080p)").
sim_id() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name: print(d["udid"]); sys.exit()
sys.exit("no simulator named " + name)' "$1"
}

mac() {
  say "mac: rendering"
  (cd Packages/JellyfinAppKit && KIT_GALLERY="$ROOT/$OUT/img" ../../scripts/with-timeout.sh 600 \
    swift test --filter "KitTests/exportsTheGallery" >"$ROOT/$OUT/logs/mac.log" 2>&1) \
    || { say "mac FAILED (see $OUT/logs/mac.log)"; tail -20 "$OUT/logs/mac.log"; exit 1; }
}

# sim <device kind> <scheme> <simulator name> <products folder>
sim() {
  local kind="$1" scheme="$2" name="$3" products="$4" id app container
  id="$(sim_id "$name")"
  say "$kind: booting $name"
  xcrun simctl boot "$id" 2>/dev/null || true
  scripts/with-timeout.sh 180 xcrun simctl bootstatus "$id" -b >/dev/null
  say "$kind: building $scheme"
  scripts/with-timeout.sh 1200 xcodebuild -project Bumper.xcodeproj -scheme "$scheme" -configuration Debug \
    -destination "id=$id" -derivedDataPath build/kit-sim build -quiet >"$OUT/logs/$kind-build.log" 2>&1 \
    || { say "$kind: BUILD FAILED (see $OUT/logs/$kind-build.log)"; grep -m5 "error:" "$OUT/logs/$kind-build.log"; exit 1; }
  app="build/kit-sim/Build/Products/$products/Bumper.app"
  xcrun simctl install "$id" "$app"
  container="$(xcrun simctl get_app_container "$id" "$BUNDLE" data)"
  rm -rf "$container/Library/Caches/kit"
  say "$kind: rendering"
  xcrun simctl launch --terminate-running-process "$id" "$BUNDLE" -kitSnapshot -mock >/dev/null
  for _ in $(seq 1 120); do
    ls "$container"/Library/Caches/kit/index-*.json >/dev/null 2>&1 && break
    sleep 1
  done
  ls "$container"/Library/Caches/kit/index-*.json >/dev/null 2>&1 \
    || { say "$kind: no pictures after 2 minutes"; cp "$container/Library/Caches/perf/trace.log" "$OUT/logs/$kind-trace.log" 2>/dev/null; exit 1; }
  sleep 1   # the index is written last; let the app finish quitting
  cp "$container"/Library/Caches/kit/* "$OUT/img/"
  xcrun simctl shutdown "$id" 2>/dev/null || true
  say "$kind: $(ls "$OUT"/img/"$kind"-*.png | wc -l | tr -d ' ') pictures"
}

for p in $PLATFORMS; do
  case "$p" in
    mac) mac ;;
    phone) sim phone BumperPhone "$PHONE_SIM" Debug-iphonesimulator ;;
    pad) sim pad BumperPhone "$PAD_SIM" Debug-iphonesimulator ;;
    tv) sim tv Bumper "$TV_SIM" Debug-appletvsimulator ;;
    *) echo "unknown platform $p"; exit 1 ;;
  esac
done

python3 scripts/kit-gallery.py "$OUT"; python3 scripts/kit-gallery.py "$OUT" --publish
say "done: $OUT/index.html"

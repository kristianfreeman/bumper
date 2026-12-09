#!/usr/bin/env bash
# Builds the iPhone app (Release, signed for the phone) and installs and opens
# it on a paired iPhone — the iPhone Duo needs Xcode 27.1, so this builds with
# it whatever xcode-select points at. Releases still build with Xcode.app.
#
#   scripts/phone-install.sh            the first paired iPhone
#   DEVICE=<udid> scripts/phone-install.sh
#   PHONE_XCODE=/Applications/Xcode-27.1.0.app scripts/phone-install.sh
#
# Signing needs the Mac's desktop session (over SSH the keychain is locked):
# run it in a Terminal window on the Mac itself.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${PHONE_XCODE:-/Applications/Xcode-27.1.0.app}/Contents/Developer"
echo "$(xcodebuild -version | head -1)"
OUT="build/phone-logs/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
if [[ -z "${DEVICE:-}" ]]; then
  xcrun devicectl list devices --json-output "$OUT/devices.json" >/dev/null 2>&1 || true
  DEVICE=$(python3 -c '
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw = d.get("hardwareProperties", {})
    if hw.get("platform") == "iOS" and hw.get("reality") == "physical" and hw.get("deviceType") == "iPhone":
        print(hw.get("udid", "")); break
' "$OUT/devices.json" 2>/dev/null || true)
fi
[[ -n "$DEVICE" ]] || { echo "no iPhone paired: plug it in, unlock it, tap Trust, and turn on Developer Mode"; exit 1; }
echo "iPhone $DEVICE"
[[ -d Bumper.xcodeproj ]] || xcodegen generate
echo "Building…"
scripts/with-timeout.sh 900 xcodebuild -project Bumper.xcodeproj -scheme BumperPhone -configuration Release \
  -destination "id=$DEVICE" -derivedDataPath build/phone -allowProvisioningUpdates -allowProvisioningDeviceRegistration build -quiet \
  >"$OUT/build.log" 2>&1 || { echo "BUILD FAILED ($OUT/build.log)"; grep -m8 "error:" "$OUT/build.log"; exit 1; }
app=$(find build/phone/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
echo "Installing ${app}…"
for attempt in 1 2 3; do
  xcrun devicectl device install app --device "$DEVICE" "$app" >"$OUT/install.log" 2>&1 && break
  [[ $attempt == 3 ]] && { echo "INSTALL FAILED ($OUT/install.log)"; tail -5 "$OUT/install.log"; exit 1; }
  echo "install attempt $attempt failed (phone locked?); retrying…"; sleep 6
done
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$bundle" >/dev/null 2>&1 \
  && echo "installed and opened $bundle" || echo "installed $bundle (unlock the phone to open it)"

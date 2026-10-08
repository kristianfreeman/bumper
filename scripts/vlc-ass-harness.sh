#!/usr/bin/env bash
# Builds and runs the standalone VLCKit memory harness (macOS slice, no
# Bumper code): plays FILE muted in a small window and prints RSS and
# phys_footprint every second.
#
#   scripts/vlc-ass-harness.sh build/heavy-ass/heavy-1080.mkv --secs 120 --start 30
#   scripts/vlc-ass-harness.sh FILE --secs 120 --start 30 --no-spu        # subpictures off
#   VLCKIT=build/vlckit-new/VLCKit.xcframework scripts/vlc-ass-harness.sh FILE …
#
# Extra arguments after the harness flags (--secs, --start, --size WxH) are
# passed to VLCLibrary as options. Audio is always disabled.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XC="${VLCKIT:-$ROOT/Vendor/VLCKit.xcframework}"
FWDIR="$(cd "$XC/macos-arm64_x86_64" && pwd)"
KEY="$(echo "$FWDIR" | shasum | cut -c1-8)"
BIN="$ROOT/build/vlc-ass-harness/harness-$KEY"
mkdir -p "$(dirname "$BIN")"
if [[ ! -x "$BIN" || "$ROOT/scripts/vlc-ass-harness/main.swift" -nt "$BIN" ]]; then
  xcrun swiftc -O -F "$FWDIR" -framework VLCKit -Xlinker -rpath -Xlinker "$FWDIR" \
    "$ROOT/scripts/vlc-ass-harness/main.swift" -o "$BIN"
fi
exec "$BIN" "$@"

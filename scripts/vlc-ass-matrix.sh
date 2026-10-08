#!/usr/bin/env bash
# Runs the VLCKit ASS memory harness under several variations, ONE AT A TIME
# (parallel runs contaminate each other and crowd the screen), snapshotting
# vmmap --summary SNAP seconds into each run. Usage:
#   scripts/vlc-ass-matrix.sh LABEL "name|file|harness args" ...
# e.g.
#   scripts/vlc-ass-matrix.sh cur "spu|heavy-1080.mkv|" "nospu|heavy-1080.mkv|--no-spu"
#   VLCKIT=build/vlckit-x/VLCKit.xcframework scripts/vlc-ass-matrix.sh new "spu|heavy-1080.mkv|"
# Files are relative to build/heavy-ass; results land in build/runs/LABEL-name.tsv.
# Each run starts at START (default 0:40) and lasts SECS (≤ 90, default 85),
# covering the OP (0:45–2:15). Window defaults to 640x360 pt (harness caps 1280x720).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/build/runs"; H="$ROOT/build/heavy-ass"
SECS="${SECS:-85}"; SNAP="${SNAP:-40}"; START="${START:-40}"
mkdir -p "$R"
label=$1; shift
for spec in "$@"; do
  IFS='|' read -r name file extra <<<"$spec"
  out="$R/$label-$name.tsv"
  # shellcheck disable=SC2086
  "$ROOT/scripts/with-timeout.sh" $((SECS + 30)) "$ROOT/scripts/vlc-ass-harness.sh" "$H/$file" \
    --secs "$SECS" --start "$START" $extra > "$out" 2>/dev/null &
  wt=$!
  sleep "$SNAP"
  hp=$(sed -n 's/^# pid=\([0-9]*\).*/\1/p' "$out")
  [[ -n "$hp" ]] && vmmap --summary "$hp" > "$R/$label-$name.vmmap.txt" 2>&1
  wait "$wt"
  pkill -f "harness-.*$H/$file" 2>/dev/null || true   # belt and braces: never leave a window open
  peak=$(awk -F'\t' '/^[0-9]/{if($4>m)m=$4; if($3>r)r=$3} END{printf "peak footprint %d MB, rss %d MB", m, r}' "$out")
  printf '%-30s %s\n' "$label-$name" "$peak"
done

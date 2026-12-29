#!/usr/bin/env bash
# Generates a tiny (~1.5 s each) multi-codec synthetic media corpus in
# /tmp/bumper-chaos-media for RemoteChaosTests rendered-frame & codec checks.
set -euo pipefail
OUT="${1:-/tmp/bumper-chaos-media}"
mkdir -p "$OUT"

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg not found; skipping synthetic chaos media generation" >&2
  exit 0
fi

gen() {
  local name="$1"; shift
  local target="$OUT/$name"
  [[ -f "$target" ]] && return 0
  ffmpeg -y -loglevel error "$@" "$target"
}

# 1. H.264 + AAC in MKV (standard)
gen h264-standard.mkv \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 \
  -f lavfi -i sine=frequency=440:duration=2 \
  -c:v libx264 -pix_fmt yuv420p -g 24 -c:a aac

# 2. H.264 + AAC in MP4 with faststart (AVPlayer native path)
gen h264-faststart.mp4 \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 \
  -f lavfi -i sine=frequency=440:duration=2 \
  -c:v libx264 -pix_fmt yuv420p -movflags +faststart -c:a aac

# 3. HEVC in MKV
gen hevc.mkv \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 \
  -f lavfi -i sine=frequency=440:duration=2 \
  -c:v libx265 -pix_fmt yuv420p -c:a aac

echo "chaos media ready in $OUT"

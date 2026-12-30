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

# 4. HEVC + E-AC-3 5.1 in MKV (Apple TV+ / modern streaming WEB-DL shape)
gen hevc-eac3-51.mkv \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=3 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=3" \
  -af "pan=5.1|FL=c0|FR=c0|FC=c0|LFE=0.5*c0|BL=0.7*c0|BR=0.7*c0" \
  -c:v libx265 -pix_fmt yuv420p -c:a eac3 -b:a 384k

# 5. H.264 + AC-3 5.1 in MKV
gen h264-ac3-51.mkv \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=3 \
  -f lavfi -i "sine=frequency=523:sample_rate=48000:duration=3" \
  -af "pan=5.1|FL=c0|FR=c0|FC=c0|LFE=0.5*c0|BL=0.7*c0|BR=0.7*c0" \
  -c:v libx264 -pix_fmt yuv420p -g 24 -c:a ac3 -b:a 384k

# 6. HEVC + FLAC 5.1 in MKV
gen hevc-flac-51.mkv \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=3 \
  -f lavfi -i "sine=frequency=659:sample_rate=48000:duration=3" \
  -af "pan=5.1|FL=c0|FR=c0|FC=c0|LFE=0.5*c0|BL=0.7*c0|BR=0.7*c0" \
  -c:v libx265 -pix_fmt yuv420p -c:a flac

# 7. HEVC + E-AC-3 5.1 in MP4 faststart (AVPlayer native path)
gen hevc-eac3-51.mp4 \
  -f lavfi -i testsrc2=size=320x180:rate=24:duration=3 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=3" \
  -af "pan=5.1|FL=c0|FR=c0|FC=c0|LFE=0.5*c0|BL=0.7*c0|BR=0.7*c0" \
  -c:v libx265 -tag:v hvc1 -pix_fmt yuv420p -movflags +faststart -c:a eac3 -b:a 384k

echo "chaos media ready in $OUT"

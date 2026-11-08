#!/usr/bin/env bash
# A small music library for the mock server, made to show a gap if there is
# one. Each album is one continuous tone, rising, cut into songs at
# arbitrary points: played gaplessly it never breaks; any gap between songs
# is a click or a silence you can hear (and see in a recording).
#   album-0 "Continuous"       FLAC, three songs     (lossless: no padding at all)
#   album-1 "Live at the Mock" AAC in .m4a, three    (encoder padding, trimmed by its gapless info)
#   album-2 "Two Sides"        MP3, two discs of two (LAME's gapless header)
set -euo pipefail
cd "$(dirname "$0")/.."
FF="${FF:-$(command -v ffmpeg || true)}"
[[ -x "$FF" ]] || { echo "needs ffmpeg on PATH (brew install ffmpeg)"; exit 1; }
OUT=TestMedia/music; TMP=$(mktemp -d); mkdir -p "$OUT"
q() { "$FF" -hide_banner -loglevel error -y "$@"; }

# tone <file> <seconds> <from Hz> <to Hz>: a rising sine, quiet, with a slow pulse.
tone() {
  q -f lavfi -i "aevalsrc='0.25*sin(2*PI*($3*t+($4-$3)*t*t/(2*$2)))*(0.75+0.25*sin(2*PI*0.5*t))':s=44100:d=$2" -ac 2 "$1"
}

# cut <source wav> <prefix> <ext> <codec args…> -- <start>…: songs from those points on.
cut_into() {
  local src=$1 prefix=$2 ext=$3; shift 3
  local codec=(); while [[ $1 != -- ]]; do codec+=("$1"); shift; done; shift
  local points=("$@") total; total=$("${FF%ffmpeg}ffprobe" -v error -show_entries format=duration -of csv=p=0 "$src")
  points+=("$total")
  for ((i = 0; i < ${#points[@]} - 1; i++)); do
    # Sample-exact cuts: atrim on samples, not seconds.
    local a b; a=$(python3 -c "print(round(${points[i]}*44100))"); b=$(python3 -c "print(round(${points[i+1]}*44100))")
    q -i "$src" -af "atrim=start_sample=$a:end_sample=$b,asetpts=N/SR/TB" "${codec[@]}" "$OUT/$prefix-$((i + 1)).$ext"
  done
}

tone "$TMP/a0.wav" 45 220 880
cut_into "$TMP/a0.wav" continuous flac -c:a flac -- 0 13.37 29.11
tone "$TMP/a1.wav" 40 330 660
cut_into "$TMP/a1.wav" live m4a -c:a aac -b:a 160k -movflags +faststart -- 0 11.83 26.4
tone "$TMP/a2.wav" 48 440 220
cut_into "$TMP/a2.wav" sides mp3 -c:a libmp3lame -b:a 192k -- 0 12.5 24.2 36.75

python3 - "$OUT" <<'PY'
import json, subprocess, sys, os
out = sys.argv[1]
def dur(f):
    return float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", os.path.join(out, f)]).decode())
albums = [
  {"id": "album-0", "title": "Continuous", "artist": "The Test Pattern", "artistId": "artist-0", "year": 2024, "genre": "Ambient",
   "songs": [{"file": f"continuous-{i}.flac", "title": t} for i, t in [(1, "Rising"), (2, "Still Rising"), (3, "Summit")]]},
  {"id": "album-1", "title": "Live at the Mock", "artist": "The Test Pattern", "artistId": "artist-0", "year": 2025, "genre": "Ambient",
   "songs": [{"file": f"live-{i}.m4a", "title": t} for i, t in [(1, "Intro (Live)"), (2, "Crowd Work (Live)"), (3, "Encore (Live)")]]},
  {"id": "album-2", "title": "Two Sides", "artist": "Sine Language", "artistId": "artist-1", "year": 2023, "genre": "Electronic",
   "songs": [{"file": f"sides-{i}.mp3", "title": t, "disc": 1 if i <= 2 else 2} for i, t in [(1, "Side A"), (2, "Flip"), (3, "Side B"), (4, "Run-out Groove")]]},
]
for a in albums:
    for s in a["songs"]: s["duration"] = dur(s["file"])
json.dump(albums, open(os.path.join(out, "manifest.json"), "w"), indent=1)
print("\n".join(f'{a["id"]}: {len(a["songs"])} songs, {sum(s["duration"] for s in a["songs"]):.2f}s' for a in albums))
PY
rm -rf "$TMP"

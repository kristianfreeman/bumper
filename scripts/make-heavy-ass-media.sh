#!/usr/bin/env bash
# Generates an MKV with a deliberately heavy ASS track, to reproduce VLC's
# libass subpicture memory blow-up outside Bumper (anime OPs with karaoke and
# typesetting killed the app on a 2017 Apple TV 4K).
#
#   scripts/make-heavy-ass-media.sh                # → build/heavy-ass/heavy-1080.mkv
#   RES=720 scripts/make-heavy-ass-media.sh        # → heavy-720.mkv (same subs, PlayRes 1920x1080)
#   DENSITY=0.25 TAG=light scripts/make-heavy-ass-media.sh   # fewer events
#   QUANT=1.0 TAG=quant scripts/make-heavy-ass-media.sh      # same events, starts snapped
#       to 1 s → far fewer distinct packet timestamps (= VLC subpictures)
#
# Timeline (DUR=210 s default): 0:00–0:45 plain dialogue, 0:45–2:15 the "OP":
# per-syllable \k/\kf karaoke with layered glow/border/blur copies and \t
# transforms, plus moving blurred signs, plus dialogue — all overlapping —
# then plain dialogue again. Output stays in the worktree's build/ (gitignored).
# Requires ffmpeg and python3.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/build/heavy-ass}"
DUR="${DUR:-210}"
RES="${RES:-1080}"
DENSITY="${DENSITY:-1.0}"
TAG="${TAG:-heavy}"
QUANT="${QUANT:-0}"
FF="${FF:-$(command -v ffmpeg || true)}"
[[ -x "$FF" ]] || { echo "needs ffmpeg on PATH"; exit 1; }
mkdir -p "$OUT"
case "$RES" in 1080) SIZE=1920x1080 ;; 720) SIZE=1280x720 ;; 2160) SIZE=3840x2160 ;; *) echo "RES=1080|720|2160"; exit 1 ;; esac

ASS="$OUT/$TAG.ass"
python3 - "$ASS" "$DUR" "$DENSITY" "$QUANT" <<'PY'
import sys, random, math
path, dur, density, quant = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
random.seed(7)
OP_START, OP_END = 45.0, 135.0
def ts(t):
    t = max(0.0, t); h = int(t // 3600); m = int(t % 3600 // 60); s = t % 60
    return f"{h}:{m:02d}:{s:05.2f}"
ev = []
def add(layer, a, b, style, text):
    if quant > 0: a = math.floor(a / quant) * quant
    ev.append(f"Dialogue: {layer},{ts(a)},{ts(min(b, dur - 0.1))},{style},,0,0,0,,{text}")
lines = ["Hikari no naka de kimi wo sagashite", "Tooku made hashiru yume no kakera",
         "Kanashimi mo zenbu dakishimete", "Ashita e to tsuzuku michi wo yuku",
         "Sora ni egaita mirai no chizu", "Mou ichido dake waratte hoshii"]
# Dialogue throughout (light baseline).
t = 1.0
while t < dur - 3:
    add(0, t, t + 2.6, "Default", random.choice(["Where are you going?", "Wait for me!",
        "I told you already.", "This again?", "We need to hurry.", "Look over there!"]))
    t += 3.0
# OP karaoke: each line is shown for 4 s; every syllable gets layered copies.
t = OP_START; row = 0
while t < OP_END:
    text = lines[row % len(lines)]; row += 1
    sylls = [s for w in text.split() for s in [w[i:i+2] for i in range(0, len(w), 2)]]
    y = 980 if row % 2 else 900
    x0 = 960 - len(sylls) * 18
    copies = max(1, int(round(4 * density)))
    k = ''.join(f"{{\\kf{random.randint(15,35)}}}{s}" for s in sylls)
    # Whole line, karaoke-filled, with glow layers under it.
    for c in range(copies):
        blur = 2 + c * 3
        add(1 + c, t - 0.3, t + 4.0, "OPKara",
            f"{{\\pos(960,{y})\\blur{blur}\\bord{2 + c*2}\\3c&H{random.randint(0,0xFFFFFF):06X}&"
            f"\\fad(300,300)\\t(0,4000,\\fscx105\\fscy105)}}{k}")
    # Per-syllable "pop" effects (what karaoke templaters emit).
    st = t
    for i, s in enumerate(sylls):
        d = random.uniform(0.15, 0.35)
        x = x0 + i * 36
        for c in range(copies):
            add(10 + c, st, st + 0.6, "OPFx",
                f"{{\\an5\\pos({x},{y - 70})\\be{1 + c}\\blur{3 + c*2}\\bord{3 + c}"
                f"\\t(0,300,\\fscx180\\fscy180\\frz{random.randint(-30,30)}\\alpha&HFF&)}}{s}")
        st += d
    # Romaji/translation line above.
    add(5, t - 0.3, t + 4.0, "OPTrans", f"{{\\blur3\\fad(200,200)}}{text.upper()}")
    t += 4.0
# Moving, blurred, rotated signs during the OP (typesetting).
nsigns = int(40 * density)
for i in range(nsigns):
    a = random.uniform(OP_START, OP_END - 6)
    b = a + random.uniform(4, 9)
    x1, y1 = random.randint(100, 1820), random.randint(80, 700)
    x2, y2 = x1 + random.randint(-300, 300), y1 + random.randint(-150, 150)
    add(20 + i % 5, a, b, "Sign",
        f"{{\\move({x1},{y1},{x2},{y2})\\frz{random.randint(-25,25)}\\blur{random.randint(1,6)}"
        f"\\bord{random.randint(2,8)}\\fs{random.randint(40,140)}"
        f"\\t(0,{int((b-a)*1000)},\\frx{random.randint(-40,40)}\\fry{random.randint(-40,40)}\\1c&H{random.randint(0,0xFFFFFF):06X}&)}}"
        f"SIGN {i:02d} — {random.choice(['Station', 'Café Luna', 'Exit', 'Notice', 'Library', 'Danger'])}")
    # Drawing-mode shape behind each sign.
    add(19, a, b, "Sign",
        f"{{\\move({x1},{y1 + 10},{x2},{y2 + 10})\\blur8\\bord0\\1c&H202020&\\alpha&H60&\\p1}}"
        f"m -260 -60 l 260 -60 l 260 60 l -260 60{{\\p0}}")
hdr = """[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080
WrapStyle: 2
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,64,&H00FFFFFF,&H000000FF,&H00000000,&H64000000,0,0,0,0,100,100,0,0,1,3,1,2,10,10,40,1
Style: OPKara,Arial Black,72,&H00FFFFFF,&H00FF8030,&H00502010,&H80000000,0,0,0,0,100,100,2,0,1,3,2,5,10,10,40,1
Style: OPFx,Arial Black,72,&H00FFFFFF,&H00FFFFFF,&H00FF8030,&H00000000,0,0,0,0,100,100,0,0,1,3,0,5,10,10,40,1
Style: OPTrans,Georgia,54,&H00E0F0FF,&H000000FF,&H00301000,&H00000000,0,1,0,0,100,100,1,0,1,2,0,8,10,10,40,1
Style: Sign,Trebuchet MS,80,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,1,0,0,0,100,100,0,0,1,4,0,5,10,10,40,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
open(path, "w").write(hdr + "\n".join(ev) + "\n")
print(f"  {len(ev)} events → {path}")
PY

# Attach the fonts the styles use (as anime releases do) when present.
ATTACH=()
for f in "/System/Library/Fonts/Supplemental/Arial Black.ttf" "/System/Library/Fonts/Supplemental/Georgia.ttf" "/System/Library/Fonts/Supplemental/Trebuchet MS.ttf"; do
  [[ -f "$f" ]] && ATTACH+=(-attach "$f")
done
N=0; META=()
for ((i = 0; i < ${#ATTACH[@]} / 2; i++)); do META+=(-metadata:s:t:$i mimetype=application/x-truetype-font); done

MKV="$OUT/$TAG-$RES.mkv"
echo "  → $MKV ($SIZE, ${DUR}s)"
"$FF" -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=size=$SIZE:rate=24000/1001:duration=$DUR" \
  -f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000" \
  -i "$ASS" \
  "${ATTACH[@]}" \
  -map 0:v -map 1:a -map 2:s -t "$DUR" \
  -c:v libx264 -preset ultrafast -crf 30 -pix_fmt yuv420p -g 48 \
  -c:a libopus -b:a 32k -c:s ass -disposition:s:0 default \
  "${META[@]}" "$MKV"
ls -lh "$MKV"

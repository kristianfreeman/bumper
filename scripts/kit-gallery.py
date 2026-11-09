#!/usr/bin/env python3
"""The kit gallery's page: build/kit-gallery/img/index-*.json → index.html.

One section per component (its summary, its knobs and their defaults), then
each preset as every platform draws it, side by side. The pictures are the
app's own (scripts/kit-gallery.sh), never redrawn here.

    python3 scripts/kit-gallery.py build/kit-gallery
"""
import html
import json
import sys
from pathlib import Path

out = Path(sys.argv[1] if len(sys.argv) > 1 else "build/kit-gallery")
indexes = {}
for f in sorted((out / "img").glob("index-*.json")):
    d = json.loads(f.read_text())
    indexes[d["device"]] = d
if not indexes:
    sys.exit(f"no index-*.json in {out / 'img'}")

ORDER = ["tv", "pad", "phone", "mac"]
LABEL = {"tv": "Apple TV", "pad": "iPad", "phone": "iPhone", "mac": "Mac"}
devices = [d for d in ORDER if d in indexes]
groups = ["Foundations", "Controls", "Cards", "Collections", "Media", "Feedback"]

# story id → {meta, presets: {preset: {theme: {device: entry}}}}
stories = {}
for dev in devices:
    for e in indexes[dev]["entries"]:
        s = stories.setdefault(e["story"], {"name": e["name"], "group": e["group"], "summary": e["summary"], "knobs": e["knobs"], "presets": {}})
        s["presets"].setdefault(e["preset"], {}).setdefault(e["theme"], {})[dev] = e
themes = []
for dev in devices:
    for e in indexes[dev]["entries"]:
        if e["theme"] not in themes:
            themes.append(e["theme"])

# --publish: each story's pictures for a device packed into one JPEG (a
# published page holds at most 511 files); each preset shows as a crop of it.
PUBLISH = "--publish" in sys.argv
sprites = {}   # (story, device) -> (file, {(preset, theme): (y offset pts, w, h)})
if PUBLISH:
    from PIL import Image
    (out / "sprites").mkdir(exist_ok=True)
    for sid, st in stories.items():
        for dev in devices:
            cells = [(p, t, e) for p, by_theme in st["presets"].items() for t, by_dev in by_theme.items() for d, e in by_dev.items() if d == dev]
            if not cells:
                continue
            scale = indexes[dev]["scale"]
            ims = [(p, t, e, Image.open(out / "img" / e["file"]).convert("RGB")) for p, t, e in cells]
            # Sprites at 1.5x: sharp on a 2x screen once fitted, a third the bytes.
            k = 1.5 / scale
            ims = [(p, t, e, im.resize((max(1, int(im.width * k)), max(1, int(im.height * k))), Image.LANCZOS)) for p, t, e, im in ims]
            W = max(im.width for *_, im in ims); H = sum(im.height for *_, im in ims)
            sheet = Image.new("RGB", (W, H)); y = 0; where = {}
            for p, t, e, im in ims:
                sheet.paste(im, (0, y)); where[(p, t)] = (y / 1.5, e["width"], e["height"]); y += im.height
            name = f"sprites/{dev}-{sid}.jpg"
            sheet.save(out / name, quality=82, optimize=True)
            sprites[(sid, dev)] = (name, where, W / 1.5, H / 1.5)

order = sorted(stories, key=lambda k: (groups.index(stories[k]["group"]) if stories[k]["group"] in groups else 99, k))
esc = html.escape


def knob_table(story):
    rows = "".join(f"<tr><td><code>{esc(k)}</code></td><td>{esc(v) if v else '<span class=empty>none</span>'}</td></tr>"
                   for k, v in sorted(story["knobs"].items()))
    return f"<table class=knobs><thead><tr><th>Parameter</th><th>Default</th></tr></thead><tbody>{rows}</tbody></table>" if rows else ""


def preset_rows(sid, story):
    out_rows = []
    for preset, by_theme in story["presets"].items():
        cells = []
        for theme in themes:
            for dev in devices:
                e = by_theme.get(theme, {}).get(dev)
                if not e:
                    continue
                alt = f'{esc(story["name"])}, {esc(preset)}, {LABEL[dev]}'
                if PUBLISH:
                    name, where, sw, sh = sprites[(sid, dev)]
                    y, w, h = where[(preset, theme)]
                    pic = (f'<svg class=crop viewBox="0 {y:.1f} {w} {h}" width="{w}" height="{h}" role=img aria-label="{alt}" data-w="{w}">'
                           f'<image href="{name}" width="{sw:.1f}" height="{sh:.1f}"/></svg>')
                else:
                    pic = f'<img loading=lazy src="img/{esc(e["file"])}" width="{e["width"]}" height="{e["height"]}" alt="{alt}" data-w="{e["width"]}">'
                cells.append(
                    f'<figure class="shot" data-theme-name="{esc(theme)}" data-device="{dev}">'
                    f'<div class=frame>{pic}</div>'
                    f'<figcaption>{LABEL[dev]} <span>{e["width"]}×{e["height"]} pt</span></figcaption></figure>')
        out_rows.append(f'<div class=preset><h4>{esc(preset)}</h4><div class=shots>{"".join(cells)}</div></div>')
    return "".join(out_rows)


nav = []
for g in groups:
    ids = [k for k in order if stories[k]["group"] == g]
    if ids:
        nav.append(f"<li class=group>{g}</li>" + "".join(f'<li><a href="#{k.replace(".", "-")}">{esc(stories[k]["name"])}</a></li>' for k in ids))

sections = []
for sid in order:
    s = stories[sid]
    sections.append(
        f'<section class=story id="{sid.replace(".", "-")}"><header><p class=eyebrow>{esc(s["group"])}</p>'
        f'<h2>{esc(s["name"])}</h2><p class=summary>{esc(s["summary"])}</p><p class=sid><code>{esc(sid)}</code> · {len(s["presets"])} presets</p></header>'
        f'{knob_table(s)}{preset_rows(sid, s)}</section>')

platform_line = " · ".join(f'{LABEL[d]} <span>{esc(indexes[d]["os"])}</span>' for d in devices)
total = sum(len(indexes[d]["entries"]) for d in devices)
device_toggles = "".join(f'<label><input type=checkbox id="dev-{d}" data-device="{d}" checked> {LABEL[d]}</label>' for d in devices)
theme_options = "".join(f'<option value="{esc(t)}">{esc(t)}</option>' for t in themes)

page = f"""<title>Bumper Component Kit</title>
<meta name="claude:viewport-fit-sides" content="cover">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Geist:wght@400;500;600;700&family=Geist+Mono:wght@400;500&display=swap">
<style>
/* Layout: a sticky component index on the left, each component a long sheet of its presets, platforms side by side. */
:root {{
  --ground: #ebe4d2; --ground-deep: #dbd4c2; --surface: #f4efe3; --line: #c9c1ad;
  --text: #0e0d0b; --quiet: #565249; --signal: #00676c; --plate: #d15b60;
  --display: "Geist", ui-sans-serif, system-ui, sans-serif;
  --body: "Geist", ui-sans-serif, system-ui, sans-serif;
  --mono: "Geist Mono", ui-monospace, SFMono-Regular, Menlo, monospace;
}}
@media (prefers-color-scheme: dark) {{ :root:not([data-theme="light"]) {{
  --ground: #0e0d0b; --ground-deep: #171614; --surface: #23211e; --line: #3a3833;
  --text: #ebe4d2; --quiet: #aaa497; --signal: #00e6ef; --plate: #d15b60; color-scheme: dark; }} }}
:root[data-theme="dark"] {{
  --ground: #0e0d0b; --ground-deep: #171614; --surface: #23211e; --line: #3a3833;
  --text: #ebe4d2; --quiet: #aaa497; --signal: #00e6ef; --plate: #d15b60; color-scheme: dark; }}
body {{ background: var(--ground); color: var(--text); font-family: var(--body); font-size: 15px; line-height: 1.5; }}
.wrap {{ display: grid; grid-template-columns: 220px minmax(0, 1fr); gap: 40px; max-width: 1600px; margin: 0 auto;
  padding-block: 32px 80px; padding-left: max(16px, env(safe-area-inset-left, 0px)); padding-right: max(16px, env(safe-area-inset-right, 0px)); }}
nav {{ position: sticky; top: calc(env(safe-area-inset-top, 0px) + 24px); align-self: start; max-height: calc(100vh - 48px); overflow: auto; }}
nav ul {{ list-style: none; margin: 0; padding: 0; display: grid; gap: 2px; }}
nav li.group {{ font: 600 11px/1 var(--mono); letter-spacing: .08em; text-transform: uppercase; color: var(--quiet); margin: 18px 0 6px; }}
nav a {{ color: var(--text); text-decoration: none; display: block; padding: 4px 8px; border-radius: 6px; }}
nav a:hover, nav a:focus-visible {{ background: var(--ground-deep); outline: none; }}
.brand {{ font: 700 13px/1 var(--mono); letter-spacing: .12em; text-transform: uppercase; display: flex; align-items: center; gap: 8px; }}
.brand::before {{ content: ""; width: 14px; height: 14px; border-radius: 3px; background: var(--plate); transform: rotate(-6deg); }}
main {{ min-width: 0; display: grid; gap: 64px; }}
.intro h1 {{ font: 700 clamp(28px, 4vw, 44px)/1.05 var(--display); letter-spacing: -.02em; margin: 0 0 12px; text-wrap: balance; }}
.intro p {{ max-width: 68ch; color: var(--quiet); margin: 0 0 8px; }}
.intro .platforms {{ font: 13px var(--mono); color: var(--text); }}
.intro .platforms span {{ color: var(--quiet); }}
.controls {{ position: sticky; top: env(safe-area-inset-top, 0px); z-index: 5; display: flex; flex-wrap: wrap; gap: 8px 20px; align-items: center;
  padding: 12px 0; background: var(--ground); border-bottom: 1px solid var(--line); font-size: 14px; }}
body::before {{ content: ""; position: fixed; inset: 0 0 auto; height: env(safe-area-inset-top, 0px); z-index: 10; background: var(--ground); }}
.controls label {{ display: inline-flex; gap: 6px; align-items: center; cursor: pointer; }}
.controls select {{ font: inherit; padding: 4px 8px; border-radius: 6px; border: 1px solid var(--line); background: var(--surface); color: var(--text); }}
.controls input {{ accent-color: var(--signal); }}
.story header {{ display: grid; gap: 4px; margin-bottom: 20px; }}
.eyebrow {{ font: 600 11px/1 var(--mono); letter-spacing: .08em; text-transform: uppercase; color: var(--signal); margin: 0; }}
.story h2 {{ font: 700 28px/1.1 var(--display); letter-spacing: -.01em; margin: 4px 0 0; }}
.summary {{ max-width: 68ch; margin: 4px 0 0; }}
.sid {{ font: 12px var(--mono); color: var(--quiet); margin: 0; }}
.knobs {{ border-collapse: collapse; font-size: 13px; margin-bottom: 24px; }}
.knobs th {{ text-align: left; font: 600 11px var(--mono); letter-spacing: .06em; text-transform: uppercase; color: var(--quiet); padding: 4px 24px 6px 0; }}
.knobs td {{ padding: 4px 24px 4px 0; border-top: 1px solid var(--line); }}
.knobs code {{ font-family: var(--mono); }}
.empty {{ color: var(--quiet); font-style: italic; }}
.preset {{ border-top: 1px solid var(--line); padding-top: 14px; margin-top: 14px; }}
.preset h4 {{ margin: 0 0 12px; font: 600 14px var(--body); }}
.shots {{ display: flex; flex-wrap: wrap; gap: 20px; align-items: flex-start; }}
.shot {{ margin: 0; display: grid; gap: 6px; min-width: 0; max-width: 100%; }}
.shot .frame {{ max-width: 100%; overflow: hidden; border-radius: 10px; outline: 1px solid var(--line); background: var(--ground-deep); }}
.shot img, .shot svg {{ display: block; max-width: 100%; height: auto; }}
.shot figcaption {{ font: 12px var(--mono); color: var(--text); }}
.shot figcaption span {{ color: var(--quiet); }}
@media (max-width: 760px) {{
  .wrap {{ grid-template-columns: minmax(0, 1fr); }}
  nav {{ position: static; max-height: none; }}
  nav ul {{ display: flex; flex-wrap: wrap; gap: 4px; }}
  nav li.group {{ width: 100%; margin: 10px 0 2px; }}
}}
</style>
<div class=wrap>
<nav aria-label="Components"><div class=brand>Bumper Kit</div><ul>{"".join(nav)}</ul></nav>
<main>
<div class=intro>
  <h1>Component Kit</h1>
  <p>Every component in the kit, as each platform draws it. Screens build only from these and change them only through the parameters listed here. A look the kit doesn't have becomes a new parameter and a new preset, never a one-off.</p>
  <p class=platforms>{platform_line} · {total} pictures</p>
</div>
<div class=controls role=group aria-label="Show">
  <label for=theme-pick>Theme <select id=theme-pick>{theme_options}</select></label>
  {device_toggles}
  <label><input type=checkbox id=actual> Actual size (points)</label>
</div>
{"".join(sections)}
</main>
</div>
<script>
const shots = [...document.querySelectorAll('.shot')];
const theme = document.getElementById('theme-pick');
const actual = document.getElementById('actual');
const devs = [...document.querySelectorAll('input[data-device]')];
function apply() {{
  const on = new Set(devs.filter(d => d.checked).map(d => d.dataset.device));
  for (const s of shots) s.hidden = s.dataset.themeName !== theme.value || !on.has(s.dataset.device);
  // Pictures are 2×: fitted, each is at most half its pixels and no wider than its column; actual size shows points 1:1.
  for (const img of document.querySelectorAll('.shot img, .shot svg')) img.style.width = actual.checked ? img.dataset.w + 'px' : '';
}}
for (const c of [theme, actual, ...devs]) c.addEventListener('change', apply);
apply();
</script>
"""
(out / ("publish.html" if PUBLISH else "index.html")).write_text(page)
print(f"{out / 'index.html'}: {len(order)} components, {total} pictures from {', '.join(LABEL[d] for d in devices)}")

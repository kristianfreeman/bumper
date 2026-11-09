#!/usr/bin/env python3
"""The component kit's rule: screens build from the kit, and style nothing themselves.

Screen code (Sources/AppFeatures) may not set its own sizes, fonts, colours,
corners, opacities or button styles, branch on the platform, or define its
own rows, cards, pills, panels and bars. Each of those belongs in
DesignSystem as a component's parameter, with a story (Kit/KitStories.swift)
so it shows in the catalog and the gallery.

Today's screens break the rule in many places; scripts/kit-baseline.json
counts them per file. The count may only go down: adding one fails (with the
lines), removing some asks for `--update` to lock the new floor in.

Every public view in DesignSystem needs a story, or a line in the
baseline's `unstoried` list until it gets one.

    scripts/kit-lint.py            check (the fast tier runs this)
    scripts/kit-lint.py --update   write today's counts as the baseline
    scripts/kit-lint.py --report   the counts by rule, worst files first
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG = ROOT / "Packages/JellyfinAppKit/Sources"
SCREENS = PKG / "AppFeatures"
KIT = PKG / "DesignSystem"
BASELINE = ROOT / "scripts/kit-baseline.json"

RULES = {
    "font-size": (r"\.system\(size:", "a point size: use a kit text style (Font.detailText, .sectionTitle…)"),
    "text-style": (r"\.font\(\.(largeTitle|title|title2|title3|headline|body|callout|subheadline|footnote|caption|caption2)\b",
                   "a system text style: use a kit text style, sized per device"),
    "padding": (r"\.padding\([^)]*\b\d", "a padding in points: use a Layout spacing token"),
    "spacing": (r"spacing:\s*\d", "a spacing in points: use a Layout spacing token"),
    "radius": (r"cornerRadius:\s*\d", "a corner radius: use the theme's or a kit shape"),
    "color": (r"Color\((red|white|hue)|\bColor\.(white|black|red|green|blue|gray|orange|yellow|purple|pink)\b|\(\.(white|black)\b",
              "a colour literal: use a theme colour"),
    "opacity": (r"\.opacity\(0?\.\d", "an opacity: use a theme colour or a kit state"),
    "frame": (r"\.frame\((width|height|maxWidth|maxHeight|minWidth|minHeight):\s*\d", "a size in points: use a Layout size"),
    "button-style": (r"\.buttonStyle\(", "a button style: use a kit control (Pill, a card, a row)"),
    "platform": (r"#if\s+!?os\(|Platform\.is(TV|Mac|Phone|Pad)\b|Layout\.device\s*==", "a platform branch: the kit component takes the difference"),
    "component": (r"^\s*(private |fileprivate )?struct \w+(Style|Row|Card|Pill|Button|Panel|Bar|Badge|Chip|Tile)\b",
                  "a component in a screen: move it into DesignSystem with a story"),
}


def count(path):
    """Rule → [(line number, text)] for one file."""
    found = {}
    for n, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        for rule, (pattern, _) in RULES.items():
            if re.search(pattern, code):
                found.setdefault(rule, []).append((n, line.strip()))
    return found


def scan():
    return {str(p.relative_to(ROOT)): count(p) for p in sorted(SCREENS.rglob("*.swift"))}


def unstoried():
    stories = (KIT / "Kit/KitStories.swift").read_text()
    names = set()
    for p in KIT.glob("*.swift"):
        names.update(re.findall(r"^public struct (\w+)(?:<[^>]*>)?\s*:\s*View\b", p.read_text(), re.M))
    return sorted(n for n in names if not re.search(rf"\b{n}\b", stories))


def main():
    results = scan()
    counts = {f: {r: len(v) for r, v in rules.items()} for f, rules in results.items()}
    missing = unstoried()
    if "--update" in sys.argv:
        BASELINE.write_text(json.dumps({"files": {f: c for f, c in counts.items() if c}, "unstoried": missing}, indent=1, sort_keys=True) + "\n")
        total = sum(sum(c.values()) for c in counts.values())
        print(f"kit: baseline written — {total} places in {sum(1 for c in counts.values() if c)} files; {len(missing)} components without a story")
        return
    if "--report" in sys.argv:
        by_rule = {r: sum(c.get(r, 0) for c in counts.values()) for r in RULES}
        for r, n in sorted(by_rule.items(), key=lambda x: -x[1]):
            print(f"{n:5}  {r:13} {RULES[r][1]}")
        print()
        for f, c in sorted(counts.items(), key=lambda x: -sum(x[1].values()))[:15]:
            print(f"{sum(c.values()):5}  {f}")
        print(f"\nwithout a story: {', '.join(missing) or 'none'}")
        return

    base = json.loads(BASELINE.read_text()) if BASELINE.exists() else {"files": {}, "unstoried": []}
    failures, lower = [], 0
    for f, rules in results.items():
        allowed = base["files"].get(f, {})
        for rule, hits in rules.items():
            over = len(hits) - allowed.get(rule, 0)
            if over > 0:
                failures.append(f"{f}: {over} new {rule} — {RULES[rule][1]}")
                failures += [f"    {f}:{n}  {text[:110]}" for n, text in hits[-min(over + 2, len(hits)):]]
        lower += sum(max(0, n - len(rules.get(r, []))) for r, n in allowed.items())
    new_unstoried = sorted(set(missing) - set(base.get("unstoried", [])))
    for name in new_unstoried:
        failures.append(f"DesignSystem: {name} has no story — add one to Kit/KitStories.swift")
    if failures:
        print("kit: screens styled themselves (scripts/kit-lint.py; the rule is in its header)")
        print("\n".join(failures))
        sys.exit(1)
    total = sum(sum(c.values()) for c in counts.values())
    note = f"; {lower} fewer than the baseline — run scripts/kit-lint.py --update to lock that in" if lower else ""
    print(f"kit: ok — {total} places screens still style themselves{note}")


main()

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
    "padding": (r"\.padding\([^)]*(?<![\w.])([1-9]|0\.)", "a padding in points: use a Space token"),
    "spacing": (r"spacing:\s*([1-9]|0\.)", "a spacing in points: use a Space token"),
    "radius": (r"cornerRadius:\s*([1-9]|0\.)", "a corner radius: use a Radius token or the theme's"),
    "color": (r"Color\((red|white|hue)|\bColor\.(white|black|red|green|blue|gray|orange|yellow|purple|pink)\b|\(\.(white|black)\b",
              "a colour literal: use a theme colour"),
    "opacity": (r"\.opacity\(0?\.\d", "an opacity: use a theme colour or a kit state"),
    "frame": (r"\.frame\([^)]*(width|height|Width|Height):\s*([1-9]|0\.)", "a size in points: use a Size token"),
    "button-style": (r"\.buttonStyle\((?!BareButtonStyle|PillButtonStyle)", "a button style: use a kit control (Pill, a card, a row)"),
    "platform": (r"#if\s+!?os\(|Platform\.is(TV|Mac|Phone|Pad)\b|Layout\.device\s*==", "a platform branch: the kit component takes the difference"),
    "navigation": (r"\bNavigation(Link|Stack|SplitView)\b",
                   "a navigation container or link: pages open through navigate(Route) (a stack inside the app's stack, or a link to a view, does nothing on iOS)"),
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
    # Stories live in KitStories.swift and in each area's kit file.
    stories = "\n".join(p.read_text() for p in (KIT / "Kit").glob("*.swift"))
    names = set()
    for p in KIT.rglob("*.swift"):
        names.update(re.findall(r"^public struct (\w+)(?:<[^>]*>)?\s*:\s*View\b", p.read_text(), re.M))
    return sorted(n for n in names if not re.search(rf"\b{n}\b", stories))


def settings_routes():
    """Every Settings page a screen links to must exist in a Release build.

    An unknown name fell through to Settings itself, so a tap looked like it
    worked; a page whose route was Debug-only did nothing on a phone."""
    root = (SCREENS / "RootView.swift").read_text().splitlines()
    explicit, prefixes, depth, inside = set(), set(), 0, False
    for line in root:
        if "case .settings(let page):" in line:
            inside = True
            continue
        if not inside:
            continue
        stripped = line.strip()
        if stripped.startswith("#if DEBUG"):
            depth += 1
        elif stripped.startswith("#endif") and depth:
            depth -= 1
        elif stripped.startswith("default:"):
            break
        elif depth == 0:
            explicit.update(re.findall(r'case "([^"]+)"', line))
            prefixes.update(re.findall(r'hasPrefix\("([^"]+)"\)', line))
    home = (SCREENS / "Settings/SettingsHome.swift").read_text()
    sections = set(re.findall(r'section\("(\w+)"', home)) | set(re.findall(r'\.id\("(\w+)"\)', home)) | {"root"}
    problems = []
    for path in sorted(SCREENS.rglob("*.swift")):
        depth = 0
        for n, line in enumerate(path.read_text().splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("#if DEBUG"):
                depth += 1
            elif stripped.startswith("#endif") and depth:
                depth -= 1
            if depth:
                continue                      # a Debug-only link to a Debug-only page
            for name in re.findall(r'\.settings\("([^"\\]*)', line):
                ok = name in explicit or name in sections or any(name.startswith(p) for p in prefixes)
                if not ok:
                    problems.append(f"{path.relative_to(ROOT)}:{n}: links to Settings page \"{name}\", which a Release build doesn't have "
                                    f"(a case in RootView's .settings switch outside #if DEBUG, or a Settings section id)")
    return problems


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
    failures += settings_routes()
    new_unstoried = sorted(set(missing) - set(base.get("unstoried", [])))
    for name in new_unstoried:
        failures.append(f"DesignSystem: {name} has no story — add one to Kit/KitStories.swift")
    if failures:
        print("kit: a rule was broken (scripts/kit-lint.py; the rules are in its header)")
        print("\n".join(failures))
        sys.exit(1)
    total = sum(sum(c.values()) for c in counts.values())
    note = f"; {lower} fewer than the baseline — run scripts/kit-lint.py --update to lock that in" if lower else ""
    print(f"kit: ok — {total} places screens still style themselves{note}")


main()

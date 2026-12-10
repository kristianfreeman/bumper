#!/usr/bin/env python3
"""The UI linter: screens are built from the primitives, nothing else.

Every screen in Packages/JellyfinAppKit/Sources/AppFeatures is made of the
primitives in DesignSystem/Primitives (Page, PageSection, Line, LineList,
PosterStack, Masthead, CardGrid, CardRow, ControlRow, ScrollingControlRow,
TileGrid) and the cards (CardLockup and
the cards built on it). Their sizes are set per device there, once. The
rules below keep screens from growing their own layouts, sizes and effects
again — what made browsing slow and every page a little different.

    scripts/ui-lint.py            check (fails on any breach)
    scripts/ui-lint.py --list     every breach, file by file

The rules (DesignSystem/Primitives/README.md says why):
  layout    no LazyVGrid / LazyHGrid / LazyVStack / LazyHStack /
            ScrollView(.horizontal) in a screen: LineList, CardGrid, CardRow,
            TileGrid, ScrollingControlRow (the system's List and Form are
            primitives of their own: Settings and sheets use them)
  effects   no .shadow / .blur / Material / .glassEffect / .drawingGroup /
            .compositingGroup / .mask in a screen
  geometry  no GeometryReader in a screen: read \\.pageWidth
  type      no .font(.system(size:)) in a screen: a Font token
  device    no `Platform.isTV ? <number>` in a screen: sizes live in the primitives
  wash      no ColorWash / TrackedBackdrop / FocusBackdrop / FocusTracker.featured
            on a browsing page

The tokens (DesignSystem/Primitives/Tokens.swift), on every screen,
full-screen media included:
  style     no system text style (.title, .headline, .caption…): a Font token
  space     no raw padding or stack spacing: a Space step
  radius    no raw corner radius: a Radius step
  dim       no raw opacity: a Dim step or a theme text role
  motion    no raw animation curve: a Motion
  state     no spinner or ContentUnavailableView on a page: WaitingLines,
            WaitingCards, EmptyState (media screens and sign-in keep theirs)

The primitives in DesignSystem are held to the token rules too.

One line can step outside a rule with its reason beside it:
    ProgressView()      // ui-lint: allow state — sign-in, not a page

Media screens — the video player, Now Playing for music and audiobooks,
the cast and debug overlays — are full-screen pictures, not pages you
browse: they keep effects, geometry, type and device sizes of their own
(listed in MEDIA, each with why). They still use the primitives for lists.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCREENS = ROOT / "Packages/JellyfinAppKit/Sources/AppFeatures"

RULES = {
    "layout": (r"\bLazy[VH](Grid|Stack)\b|ScrollView\(\.horizontal",
               "a raw grid or sideways row: use LineList, CardGrid, CardRow, TileGrid or ScrollingControlRow"),
    "effects": (r"\.shadow\(|\.blur\(|\bMaterial\b|\.(ultraThin|thin|regular|thick|ultraThick)Material\b|\.glassEffect\(|\.drawingGroup\(|\.compositingGroup\(|\.mask\(",
                "a shadow, blur, material or offscreen pass: none on a page"),
    "geometry": (r"\bGeometryReader\b", "GeometryReader: read \\.pageWidth"),
    "type": (r"\.font\(\.system\(size:", "a raw font size: use a Font token (.pageTitle, .lineTitle…)"),
    "device": (r"Platform\.isTV\s*\?\s*-?[0-9]|\b(tv|phone|isPhone|isTV|isMac|isPad|wide|compact|full)\b[^?\n]{0,24}\?\s*(-?[0-9]|\.(largeTitle|title[23]?|headline|subheadline|body|callout|footnote|caption2?)\b)",
               "a per-device number or type size in a screen: put it in the primitives' metrics"),
    "wash": (r"\b(ColorWash|TrackedBackdrop|FocusBackdrop)\b|\.featured\b", "a background that follows focus"),
    # The tokens (DesignSystem/Primitives/Tokens.swift): these hold on every
    # screen, full-screen media included.
    "style": (r"\.font\(\.(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b",
              "a system text style: use a Font token (.lineTitle, .detailText, .symbol…)"),
    "space": (r"\bspacing:\s*[1-9][0-9]*(\.[0-9]+)?\b|\.padding\((\.[a-zA-Z]+\s*,\s*)?[1-9][0-9]*(\.[0-9]+)?\)",
              "a raw spacing: use a Space step (Space.s, Space.l…)"),
    "radius": (r"cornerRadius:\s*[0-9]", "a raw corner radius: use Radius.small / .medium / .large or theme.cardCornerRadius"),
    "dim": (r"\.opacity\([^)]*\b0?\.[0-9]", "a raw opacity: use a Dim step or a theme text role"),
    "state": (r"\bContentUnavailableView\b|\bProgressView\(\)", "a spinner or system empty view on a page: WaitingLines / WaitingCards / EmptyState"),
    "motion": (r"\.(easeOut|easeIn|easeInOut|spring|smooth|snappy|bouncy|interactiveSpring|interpolatingSpring)\b",
               "a raw animation curve: use Motion.focus / .change / .crossfade"),
}

# Full-screen media: exempt from the rules listed, and why.
MEDIA = {
    "Player/": ({"effects", "geometry", "wash", "state"}, "the video player draws over the picture (its sizes are OverlayMetrics, TouchMetrics, EndCardMetrics)"),
    "Music/MusicNowPlaying.swift": ({"effects", "geometry"}, "Now Playing is a full-screen picture (its sizes are NowPlayingMetrics)"),
    "Audiobooks/AudiobookViews.swift": ({"effects"}, "a book's Now Playing is a full-screen picture (its sizes are NowPlayingMetrics)"),
    "Cast.swift": ({"effects", "geometry", "state"}, "the TV link sheet draws over the player"),
    "Debug/": ({"effects", "geometry", "type", "device", "layout", "style", "space", "radius", "dim", "motion", "state"}, "debug overlays, never shipped to people"),
    "Onboarding/": ({"type", "device", "geometry", "state"}, "sign-in is a one-off full-screen form"),
}

# Breaches not yet moved onto the primitives: file → {rule: count}. Each
# count may only go down; a file not listed may have none. Empty is the goal.
ALLOWED: dict[str, dict[str, int]] = {}


# The primitives themselves (DesignSystem) are where layout, effects and
# per-device sizes live, but they speak the same tokens as the screens.
DESIGN = ROOT / "Packages/JellyfinAppKit/Sources/DesignSystem"
TOKEN_RULES = {"style", "space", "radius", "dim", "motion"}
# Where the tokens and themes are defined, and the picture pipeline's own
# drawing (not views).
DESIGN_SKIP = {"Primitives/Tokens.swift", "Theme.swift", "ThemeCatalog.swift", "BrandTheme.swift"}


def exempt(rel: str) -> set[str]:
    out: set[str] = set()
    for prefix, (rules, _) in MEDIA.items():
        if rel == prefix or rel.startswith(prefix):
            out |= rules
    return out


def strip(line: str) -> str:
    """The code on a line, without its comment or string literals."""
    line = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
    return line.split("//", 1)[0]


def files():
    for path in sorted(SCREENS.rglob("*.swift")):
        rel = str(path.relative_to(SCREENS))
        yield path, rel, exempt(rel)
    for path in sorted(DESIGN.rglob("*.swift")):
        rel = str(path.relative_to(DESIGN))
        if rel in DESIGN_SKIP:
            continue
        yield path, "DesignSystem/" + rel, set(RULES) - TOKEN_RULES


def scan() -> dict[str, dict[str, list[int]]]:
    found: dict[str, dict[str, list[int]]] = {}
    for path, rel, skip in files():
        for n, raw in enumerate(path.read_text().splitlines(), 1):
            code = strip(raw)
            # "// ui-lint: allow <rule> — why": one line, with its reason.
            allowed = set(re.findall(r"ui-lint: allow (\w+) — \S", raw))
            for rule, (pattern, _) in RULES.items():
                if rule not in skip and rule not in allowed and re.search(pattern, code):
                    found.setdefault(rel, {}).setdefault(rule, []).append(n)
    return found


def main() -> int:
    found = scan()
    if "--list" in sys.argv:
        for rel, rules in found.items():
            for rule, lines in rules.items():
                print(f"{rel}: {rule} ×{len(lines)} (lines {', '.join(map(str, lines))})")
        return 0
    failed = False
    for rel, rules in found.items():
        for rule, lines in rules.items():
            allowed = ALLOWED.get(rel, {}).get(rule, 0)
            if len(lines) > allowed:
                failed = True
                print(f"✘ {rel}:{lines[0]}: {RULES[rule][1]} ({rule}; {len(lines)} here, {allowed} allowed: lines {', '.join(map(str, lines))})")
    for rel, rules in ALLOWED.items():
        for rule, allowed in rules.items():
            have = len(found.get(rel, {}).get(rule, []))
            if have < allowed:
                print(f"↓ {rel}: {rule} down to {have} from {allowed}: lower it in scripts/ui-lint.py")
    if failed:
        print("UI lint failed: screens are built from DesignSystem/Primitives (see its README).")
        return 1
    print(f"UI lint: clean ({sum(len(l) for r in found.values() for l in r.values())} allowed breaches left)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

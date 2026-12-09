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
    "device": (r"Platform\.isTV\s*\?\s*-?[0-9]", "a per-device number in a screen: put it in the primitives' metrics"),
    "wash": (r"\b(ColorWash|TrackedBackdrop|FocusBackdrop)\b|\.featured\b", "a background that follows focus"),
}

# Full-screen media: exempt from the rules listed, and why.
MEDIA = {
    "Player/": ({"effects", "geometry", "type", "device", "wash"}, "the video player draws over the picture"),
    "Music/MusicNowPlaying.swift": ({"effects", "geometry", "type", "device"}, "Now Playing is a full-screen picture"),
    "Audiobooks/AudiobookViews.swift": ({"effects", "geometry", "type", "device"}, "a book's Now Playing is a full-screen picture"),
    "Detail/ItemDetailView.swift": ({"wash"}, "a title's page shows its own backdrop (still, not following focus)"),
    "Cast.swift": ({"effects", "geometry"}, "the TV link sheet draws over the player"),
    "Debug/": ({"effects", "geometry", "type", "device", "layout"}, "debug overlays, never shipped to people"),
    "Onboarding/": ({"type", "device", "geometry"}, "sign-in is a one-off full-screen form"),
}

# Breaches not yet moved onto the primitives: file → {rule: count}. Each
# count may only go down; a file not listed may have none. Empty is the goal.
ALLOWED: dict[str, dict[str, int]] = {}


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


def scan() -> dict[str, dict[str, list[int]]]:
    found: dict[str, dict[str, list[int]]] = {}
    for path in sorted(SCREENS.rglob("*.swift")):
        rel = str(path.relative_to(SCREENS))
        skip = exempt(rel)
        for n, raw in enumerate(path.read_text().splitlines(), 1):
            code = strip(raw)
            for rule, (pattern, _) in RULES.items():
                if rule not in skip and re.search(pattern, code):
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

#!/usr/bin/env python3
"""The runtime & concurrency linter for playback code.

Companion to scripts/ui-lint.py: encodes the hard-won playback/concurrency
invariants across PlaybackCore, VLCPlayback, and AppFeatures/Player so future
changes cannot reintroduce leaked continuations, main-thread blocking,
unbounded teardown races, or zombie cancellation fallbacks.

    scripts/runtime-lint.py            check (fails on any breach)
    scripts/runtime-lint.py --list     every breach, file by file

The rules:
  raw-continuation     no stored `CheckedContinuation` vars: use
                       PendingContinuation / PendingThrowingContinuation
  blocking-sync        no `DispatchSemaphore` or `.sync {` in playback
                       sources (blocks @MainActor under NonisolatedNonsendingByDefault)
  global-queue         no `DispatchQueue.global(` in VLCPlayback or Player:
                       use a dedicated serial queue or structured Task
  untracked-observer   no discarded `NotificationCenter.default.addObserver(forName:`
                       return value (store and remove in stop())
  raw-fallback-catch   no ad-hoc remote fallback `catch` checking `engine.kind == .vlc`
                       directly: route through RemoteFallbackPolicy so
                       CancellationError and stopped sessions are guarded
  dead-end-error       every error EmptyState ("Can't …", "Session Expired", "Unable …")
                       in AppFeatures must provide a recovery action block `{ ... }`
  cloud-signin-task    never invoke `signInFromCloud()` from a SwiftUI `.task`
                       modifier (swapping OnboardingView cancels the task and
                       creates an infinite flashing loop); use `startCloudSignIn()`

One line can step outside a rule with its reason beside it:
    DispatchSemaphore(value: 0)   // runtime-lint: allow blocking-sync — why
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGETS = [
    ROOT / "Packages/JellyfinAppKit/Sources/PlaybackCore",
    ROOT / "Packages/JellyfinAppKit/Sources/VLCPlayback",
    ROOT / "Packages/JellyfinAppKit/Sources/AppFeatures/Player",
]

RULES = {
    "raw-continuation": (
        r"\bvar\s+\w+\s*:\s*[^\n]*\bCheckedContinuation<",
        "a raw stored CheckedContinuation: use PendingContinuation / PendingThrowingContinuation",
    ),
    "blocking-sync": (
        r"\bDispatchSemaphore\b|\bqueue\.sync\s*\{",
        "synchronous blocking (`DispatchSemaphore` or `queue.sync`): use async continuations so @MainActor is never blocked",
    ),
    "global-queue": (
        r"\bDispatchQueue\.global\(",
        "unbounded `DispatchQueue.global(...)` in playback: use a dedicated serial queue or structured concurrency",
    ),
    "untracked-observer": (
        r"^\s*NotificationCenter\.default\.addObserver\(forName:",
        "discarded NotificationCenter observer token: store and remove it in stop()",
    ),
    "raw-fallback-catch": (
        r"\bcatch\b[^\n]*\bengine\.kind\s*==\s*\.vlc\b",
        "ad-hoc remote fallback catch: route through RemoteFallbackPolicy so CancellationError/stopped sessions are never caught",
    ),
}

# Files that legitimately own low-level primitives.
EXEMPT_FILES = {
    "PlaybackCore/LifecyclePrimitives.swift": {"raw-continuation"},
}

ALLOW_RE = re.compile(r"//\s*runtime-lint:\s*allow\s+([\w,\s-]+?)(?:\s+[—-]|$)")


def strip_comments_and_strings(line: str) -> str:
    # Keep line-start whitespace for `untracked-observer`, strip `//` comments.
    out = []
    in_str = False
    i = 0
    while i < len(line):
        c = line[i]
        if in_str:
            if c == "\\" and i + 1 < len(line):
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append('""')
            i += 1
            continue
        if c == "/" and i + 1 < len(line) and line[i + 1] == "/":
            break
        out.append(c)
        i += 1
    return "".join(out)


def scan() -> list[tuple[str, int, str, str]]:
    breaches: list[tuple[str, int, str, str]] = []
    for base in TARGETS:
        if not base.exists():
            continue
        for path in sorted(base.rglob("*.swift")):
            rel = path.relative_to(ROOT / "Packages/JellyfinAppKit/Sources").as_posix()
            exempt = EXEMPT_FILES.get(rel, set())
            for lineno, raw in enumerate(path.read_text().splitlines(), 1):
                allow_match = ALLOW_RE.search(raw)
                allowed = set()
                if allow_match:
                    allowed = {tok.strip() for tok in re.split(r"[,\s]+", allow_match.group(1)) if tok.strip()}
                code = strip_comments_and_strings(raw)
                if not code.strip():
                    continue
                for rule, (pattern, message) in RULES.items():
                    if rule in exempt or rule in allowed:
                        continue
                    if re.search(pattern, code):
                        breaches.append((rel, lineno, rule, message))
    # Check every AppFeatures screen for dead-end error EmptyStates (no action closure)
    # and self-cancelling `.task { ... signInFromCloud() }` loops.
    features_root = ROOT / "Packages/JellyfinAppKit/Sources/AppFeatures"
    error_empty_re = re.compile(r'EmptyState\(\s*"(?:Can[’\']t|Unable|Session Expired|Failed)')
    cloud_task_re = re.compile(r"\.task\b[^\n]*signInFromCloud\s*\(")
    if features_root.exists():
        for path in sorted(features_root.rglob("*.swift")):
            rel = path.relative_to(ROOT / "Packages/JellyfinAppKit/Sources").as_posix()
            lines = path.read_text().splitlines()
            for idx, raw in enumerate(lines):
                code = strip_comments_and_strings(raw)
                if cloud_task_re.search(code):
                    if not (ALLOW_RE.search(raw) and "cloud-signin-task" in ALLOW_RE.search(raw).group(1)):
                        breaches.append((rel, idx + 1, "cloud-signin-task", "signInFromCloud() inside a SwiftUI .task self-cancels when the view swaps; call AppModel.startCloudSignIn() instead"))
                if not error_empty_re.search(raw):
                    continue
                if ALLOW_RE.search(raw) and "dead-end-error" in ALLOW_RE.search(raw).group(1):
                    continue
                # Look ahead across the EmptyState(...) call (up to 4 lines) for a trailing action closure `{`.
                window = "\n".join(lines[idx : min(len(lines), idx + 4)])
                if ") {" not in window and "){" not in window:
                    breaches.append((rel, idx + 1, "dead-end-error", "error EmptyState has no recovery action closure `{ ... }`"))
    return breaches


def main() -> int:
    list_all = "--list" in sys.argv[1:]
    breaches = scan()
    if not breaches:
        print("Runtime lint: clean (0 breaches)")
        return 0
    for rel, lineno, rule, message in breaches:
        print(f"✘ {rel}:{lineno} [{rule}] {message}")
    if not list_all:
        print(f"\nRuntime lint failed: {len(breaches)} breach(es).")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())

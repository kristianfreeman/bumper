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
  no-monotonic-clock   never pass `:clock-master=monotonic` to VLCKit: always
                       pace video to the hardware audio clock (`:clock-master=audio`)
                       so eARC/AirPlay/WAN jitter never glitches audio
  dead-end-error       every error EmptyState ("Can't …", "Session Expired", "Unable …")
                       in AppFeatures must provide a recovery action block `{ ... }`
  branch-task          no SwiftUI `.task` attached inside a runtime `if`/`else`/`switch`
                       branch in AppFeatures: mutating the branch's condition inside the
                       task unmounts the view, self-cancels the task, and causes infinite
                       flashing loops (own the task on the model or outer container)
  cloud-signin-task    never invoke `signInFromCloud()` from a SwiftUI `.task`
                       modifier; call `AppModel.startCloudSignIn()` instead
  home-error-swallow   never swallow `resumeItems` / `nextUp` errors with `try?`
                       directly in HomeView Phase 1 when `knownViews` may skip
                       `userViews()`, or convert `URLError.cancelled` into
                       `JellyfinError.transport` in JellyfinClient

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
    "no-monotonic-clock": (
        r"clock-master=monotonic",
        "`:clock-master=monotonic` forces audio resampling/drops under soundbar/AirPlay/WAN latency: always use `:clock-master=audio`",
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


def strip_comments_only(line: str) -> str:
    """Strip `//` comments while preserving string literals (for option-string rules)."""
    out = []
    in_str = False
    i = 0
    while i < len(line):
        c = line[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < len(line):
                out.append(line[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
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
                code_with_strings = strip_comments_only(raw)
                if not code.strip():
                    continue
                for rule, (pattern, message) in RULES.items():
                    if rule in exempt or rule in allowed:
                        continue
                    haystack = code_with_strings if rule == "no-monotonic-clock" else code
                    if re.search(pattern, haystack):
                        breaches.append((rel, lineno, rule, message))
    # Check every AppFeatures screen for:
    # 1. dead-end error EmptyStates (no recovery action closure)
    # 2. self-cancelling `.task` inside runtime `if`/`else`/`switch` branches (`branch-task`)
    # 3. `signInFromCloud()` called inside any SwiftUI `.task` (`cloud-signin-task`)
    features_root = ROOT / "Packages/JellyfinAppKit/Sources/AppFeatures"
    error_empty_re = re.compile(r'EmptyState\(\s*"(?:Can[’\']t|Unable|Session Expired|Failed)')
    cloud_task_re = re.compile(r"\.task\b[^\n]*signInFromCloud\s*\(")
    view_task_re = re.compile(r"(?:^|[\s\)\]}])\.task(?:\s*\(|\s*\{)")
    branch_open_re = re.compile(r"^(?:\}\s*)?(?:else\s+if\b|else\b|if\b(?!\s*#available\b)|switch\b)")
    if features_root.exists():
        for path in sorted(features_root.rglob("*.swift")):
            rel = path.relative_to(ROOT / "Packages/JellyfinAppKit/Sources").as_posix()
            lines = path.read_text().splitlines()
            brace_stack: list[str] = []
            for idx, raw in enumerate(lines):
                allow_match = ALLOW_RE.search(raw)
                allowed = (
                    {tok.strip() for tok in re.split(r"[,\s]+", allow_match.group(1)) if tok.strip()}
                    if allow_match
                    else set()
                )
                code = strip_comments_and_strings(raw)
                stripped = code.strip()
                if cloud_task_re.search(code) and "cloud-signin-task" not in allowed:
                    breaches.append((rel, idx + 1, "cloud-signin-task", "signInFromCloud() inside a SwiftUI .task self-cancels when the view swaps; call AppModel.startCloudSignIn() instead"))
                if view_task_re.search(code) and "branch" in brace_stack and "branch-task" not in allowed:
                    breaches.append((rel, idx + 1, "branch-task", "SwiftUI .task inside a runtime if/else/switch branch can self-cancel and loop if it mutates branch state; move the task to the model or outer container"))
                if error_empty_re.search(raw) and "dead-end-error" not in allowed:
                    # Look ahead across the EmptyState(...) call (up to 4 lines) for a trailing action closure `{`.
                    window = "\n".join(lines[idx : min(len(lines), idx + 4)])
                    if ") {" not in window and "){" not in window:
                        breaches.append((rel, idx + 1, "dead-end-error", "error EmptyState has no recovery action closure `{ ... }`"))
                # Update brace stack after evaluating the line so `} else {` closes
                # the previous branch before opening the next one.
                if stripped and not stripped.startswith("#"):
                    opens_branch = bool(branch_open_re.match(stripped))
                    last_open_pos = code.rfind("{") if opens_branch else -1
                    for pos, ch in enumerate(code):
                        if ch == "{":
                            brace_stack.append("branch" if pos == last_open_pos else "other")
                        elif ch == "}" and brace_stack:
                            brace_stack.pop()
    # Check HomeView & JellyfinClient for silent Home-load error swallowing:
    # 1. `JellyfinClient.send` must rethrow `CancellationError` for `URLError(.cancelled)`.
    client_path = ROOT / "Packages/JellyfinAppKit/Sources/JellyfinAPI/JellyfinClient.swift"
    if client_path.exists():
        code_lines = [strip_comments_and_strings(l) for l in client_path.read_text().splitlines()]
        code_text = "\n".join(code_lines)
        if re.search(r"\bcatch\s+(?:let\s+\w+\s+as|is)\s+URLError\b", code_text):
            if not re.search(r"\.cancelled\b[^\n]*throw\s+CancellationError\s*\(", code_text):
                breaches.append((
                    "JellyfinAPI/JellyfinClient.swift",
                    1,
                    "home-error-swallow",
                    "JellyfinClient.send catches URLError without rethrowing CancellationError for .cancelled",
                ))

    # 2. `HomeView.swift` Phase 1 must never swallow `resumeItems` / `nextUp` errors with bare `try?`
    #    while `knownViews` can skip `client.userViews()`.
    home_path = ROOT / "Packages/JellyfinAppKit/Sources/AppFeatures/Home/HomeView.swift"
    if home_path.exists():
        for idx, raw in enumerate(home_path.read_text().splitlines(), 1):
            code = strip_comments_and_strings(raw)
            if re.search(r"try\?\s+await\s+(?:(?:resume|nextUp)\.items|[^\n]*(?:resumeItems|nextUp)\s*\()", code):
                breaches.append((
                    "AppFeatures/Home/HomeView.swift",
                    idx,
                    "home-error-swallow",
                    "Phase 1 HomeView swallows resume/nextUp errors with try?; capture Result so cached knownViews never hides network/401 failures",
                ))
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

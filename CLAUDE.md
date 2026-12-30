# Bumper

A native Jellyfin player for Apple TV, iPhone, iPad and Mac. Nearly all code
is shared in `Packages/JellyfinAppKit`; the app targets (`App/` for the TV,
`iPhone/`, `Mac/`, `TopShelfExtension/`) are thin shells.

## Every change works the same on every platform

The TV, iPhone, iPad and Mac apps are one app. A change made for one of them
is made for all of them, in the same change.

### Required feature workflow (Coordinator → Per-Platform Subagents → Coordinator Review)

For every non-trivial feature or UI/behavior change, run a three-phase workflow
so no platform is ever forgotten or left half-migrated:

1. **Coordinator designs & lands the shared core**: design the feature, define
   the shared `AppCore` / `DesignSystem` / `AppFeatures` contract, and write
   explicit per-platform acceptance criteria (behavior, layout, settings,
   entitlements, tests).
2. **Dedicated subagent per platform (`tvOS`, `iOS / iPadOS`, `macOS`)**: spin
   up one subagent per platform in parallel to implement and audit that
   platform's shell, views, navigation/focus, Info.plist/entitlements,
   typography/tokens, and platform-specific verification (build + tests/checks).
3. **Coordinator reviews & integrates**: review every platform's diff side by
   side for parity, verify `scripts/bumper lint`, `scripts/bumper test fast`,
   `scripts/bumper build all`, and `scripts/bumper test crawler` (plus platform
   UI tiers as needed) all pass before shipping.

- Behaviour and features match everywhere. Where a platform needs its own
  form (the Mac's window toolbar, the TV's focus, a phone's narrower grid),
  build that form too — don't leave a platform on the old behaviour.
- Put shared behaviour in shared code; platform differences go through the
  helpers in `DesignSystem/Platform.swift` (and `Layout.device`), not
  scattered `#if`s.
- Verify on every platform before calling it done: build TV, iPhone (and
  iPad) and Mac; screenshot the affected screens on each (TV and iPad/iPhone
  simulators, the Mac app); run the TV UI tiers that cover it
  (`scripts/test.sh smoke|tabs|settings|profile|player`). Playback and
  scrolling feel are checked on the real Apple TV (`scripts/device-*.sh`).
- Tests use `-mock`, never a real Jellyfin sign-in.

## Layout

- Screens are built from the UI primitives in
  `DesignSystem/Primitives` (`Page`, `PageSection`, `Line`, `LineList`,
  `CardGrid`, `CardRow`, `Masthead`, …), whose sizes are set per device
  there. `scripts/ui-lint.py` enforces it (no raw lazy grids or sideways
  rows, shadows, blurs, `GeometryReader`, raw font sizes or per-device
  numbers in a screen) and runs before `scripts/test.sh fast`. A new need
  is a new primitive, not a one-off; its README says why and how.
- Below them, the tokens (`Primitives/Tokens.swift`): a `Font` token, a
  `Space` step, a `Radius`, a `Dim` and a `Motion` — never a system text
  style, a raw padding, radius, opacity or animation curve. The linter
  holds every screen to them, full-screen media and the primitives too.
- Pages read their width from `@Environment(\.pageWidth)` (set around every
  page by the shared navigation stack and each tab). Never measure a page
  from its own content or keep its width as state.
- Prefer the platform's own behaviour (focus scrolling, toolbars, sidebars)
  over custom machinery; custom scroll/focus code has repeatedly felt janky.

## Playback & remote reliability

Remote playback and engine lifecycle are guarded the same way layout is:

- `scripts/runtime-lint.py` runs alongside `scripts/ui-lint.py` before
  `scripts/test.sh fast`, `scripts/test.sh chaos`, CI, and `scripts/release.sh`.
  It enforces:
  - No raw stored `CheckedContinuation` vars — use `PendingContinuation` /
    `PendingThrowingContinuation` (`PlaybackCore/LifecyclePrimitives.swift`) so
    continuations can never leak or double-resume.
  - No `DispatchSemaphore` or `queue.sync` in playback code (under
    `NonisolatedNonsendingByDefault`, `nonisolated async` runs on `@MainActor`).
  - No `DispatchQueue.global(...)` teardown in `VLCPlayback` / `Player` — use
    the serial `teardownQueue` and keep `surface` alive until released on main.
  - Always store and remove `NotificationCenter` observer tokens.
  - Route remote fallback decisions through `RemoteFallbackPolicy` so
    `CancellationError`, stopped sessions, and HLS-fallback bounce loops (runtime
    errors and ASS/PGS subtitle selection) can never regress.
- **No backgrounding of video**: `AppModel.enterBackground()` pauses active
  video (and cancels `.preparing` loads, releases prepared streams, stops PiP
  and theme music) on `scenePhase == .background`. Automatic inline PiP stays
  off. Music and audiobooks are intentionally untouched and keep playing via
  `UIBackgroundModes: [audio]`.
- **Reproduce every field crash or remote bug in tests first**: before fixing a
  playback bug, add a deterministic failing test in
  `VLCPlaybackTests/RemoteChaosTests.swift` (adversarial WAN proxy + real
  macOS `VLCEngine`) or `AppFeaturesTests/PlayerViewTests.swift` (sign into
  `MockJellyfinProtocol.remoteBaseURL` so `!url.isOnLocalNetwork` paths run).
  Use `scripts/triage-crash.py <path-to-.ips-or-.xccrashpoint>` to extract
  exception/Jetsam details and Bumper/VLCKit frames from Apple TV / TestFlight
  crash logs, then run `scripts/test.sh chaos` (~6 s) and `scripts/test.sh fast`.
- `scripts/release.sh` runs `ui-lint.py`, `runtime-lint.py`, and
  `scripts/test.sh fast` automatically before archiving to TestFlight.

## Adversarial UX & state invariants

Happy-path tests miss real-world failures. Every screen, network path, or account
change must satisfy these invariants (enforced by `runtime-lint.py`,
`AppFeaturesTests/RootLaunchMatrixTests.swift`, `AppFeaturesTests/ScreenMatrixTests.swift`,
and `AppFeaturesTests/AdversarialStateTests.swift` inside `scripts/test.sh fast`):

- **Every field bug must produce a class-level deterministic guard**: never just
  patch one symptom. Pair every field fix with (1) a static invariant in
  `runtime-lint.py` / `ui-lint.py` when expressible statically, (2) a state-matrix
  or convergence test that exercises the real entry point (`RootView`) or engine,
  and (3) a simulator UI test when focus or platform SwiftUI lifecycle is involved.
- **No `.task` inside runtime conditional view branches (`branch-task` lint)**:
  never attach SwiftUI `.task` directly to a view inside a runtime `if`/`else`/`switch`
  branch (`runtime-lint.py` blocks it). Async workflows that transition screen,
  auth, or app state must be owned by an `@Observable` model (`AppModel`, `*Model`)
  or an outer container view that does not unmount when that state changes — so a
  view swap can never self-cancel its own task into an infinite flashing loop.
- **Always verify entry-point convergence through `RootView`**: launch, onboarding,
  iCloud sign-in, failover, sign-out, and account-switching changes must pass
  `RootLaunchMatrixTests.swift` (zero state oscillation, bounded I/O, actionable
  escape hatches on every state) and `FocusCrawlerTests.testColdLaunchCloudSignInConvergesToHome`.
- **No dead-end error states**: every error `EmptyState` (`Can't …`, `Session Expired`,
  `Unable …`) must offer an explicit recovery action (`Add Remote Address`,
  `Change Address`, `Sign In Again`, `Downloads`, `Close`, etc.) — enforced by
  `runtime-lint.py` (`dead-end-error`).
- **Never guess OS permissions from a generic transport error**: probe actual OS
  denial (`LocalNetworkAccess.checkPermission()`) before blaming Local Network
  settings, and support multi-address (`Local` + `Remote`) automatic failover via
  `ServerReachability` everywhere a server is reached (Home, foreground, network
  change, and `signInFromCloud`).
- **Test failure & transition paths with fault injection**: use
  `MockJellyfinProtocol.faultsByDeviceId` (`.offline`, `.unauthorized`,
  `.serverError`, `.htmlProxyError`, `.delayed`, or host-scoped LAN-down /
  remote-up) to test real screens under failure, session expiry, and multi-account
  switches.
- **Full-page focus traversal on tvOS**: any change to a scrollable tvOS page
  (Settings, Home, Library, Detail, Profile) must verify top-to-bottom focus
  navigation without focus skips or traps (`scripts/bumper test crawler`).

## Releases & TestFlight testing notes

Use the single prefix-approvable CLI (`scripts/bumper`) for all lint, build,
test, release, TestFlight, website, and diagnostics commands — never assemble
ad-hoc inline `ENV=... $(...)` command strings:

- `scripts/bumper lint` · `scripts/bumper test [tier]` · `scripts/bumper build all`
- `scripts/bumper generate` (regenerates `website/changelog/index.html` + `Bumper.xcodeproj`)
- `scripts/bumper release` (runs pre-release gate, archives + uploads all 3 platforms, and dispatches `.github/workflows/testflight.yml` off-machine so `What to Test`, `Friends & Family`, and Beta App Review finish cleanly without holding a local terminal open; pass `--wait` to poll locally)
- `scripts/bumper testflight status` / `scripts/bumper testflight sync <build> <ver>`
- `scripts/bumper site deploy` · `scripts/bumper diag fetch <id>` / `repro <id>`

Every release MUST update and verify all release/testing notes before calling the release done:

1. Bump `MARKETING_VERSION` in `project.yml`, add a clear user-facing entry in `CHANGELOG.md` (this becomes TestFlight's **What to Test** notes), and run `scripts/bumper generate`.
2. Ship via `scripts/bumper git-release <version>` and `scripts/bumper release`.
3. Verify via `scripts/bumper testflight status` (or the GitHub Actions `testflight.yml` run) that **every** platform (`tvos`, `ios`, `macos`) has `What to Test set`, `in Friends & Family yes`, and review submission.

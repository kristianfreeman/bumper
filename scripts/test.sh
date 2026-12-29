#!/usr/bin/env bash
# Tiered test loop. Pick the smallest tier that covers your change.
#
# House rule: one focused, quick test per behaviour (exhaustive variants are
# opt-in, e.g. EXTENSIVE=1). Every step is hang-protected by a tree-killing
# timeout sized to the step, so a stall fails in seconds, not minutes.
#
#   scripts/test.sh                 fast   ~10 s  linters, core logic, WAN chaos, and screens in-process (AppFeaturesTests), on macOS
#   scripts/test.sh chaos                  ~6 s   runtime-lint + PlaybackCoreTests + VLCPlaybackTests (WAN chaos + real VLCKit)
#   scripts/test.sh perf                   ~20 s  same tests optimized: timing budgets enforced
#   scripts/test.sh unit                   ~1 min core tests on the tvOS simulator
#   scripts/test.sh smoke [test]           ~25 s  deep-linked UI checks (optionally one test)
#   scripts/test.sh player [test]          ~15 s  player controls on real clips (TestMedia/)
#   scripts/test.sh tabs [test]            ~15 s  the tab bar along the top, and Up/Down/Menu focus routing
#   scripts/test.sh profile [test]         ~15 s  Home profile corner: menu, sleep timer, stats
#   scripts/test.sh settings [test]        ~15 s  Settings tab navigation
#   scripts/test.sh people [test]          ~40 s  cast and crew pages, trailers and extras on a film's page
#   scripts/test.sh search [test]          ~20 s  global search, with the search service running locally
#   scripts/test.sh one Class[/test]       any one TV UI test class or test
#   scripts/test.sh phone [Class[/test]]   ~2 min the iPhone UI tests (not the companion: companion-check.sh)
#   scripts/test.sh device                 playback + seek speed on the real Apple TV (the playback truth)
#   scripts/test.sh seek                   seek/skip speed in the simulator (EXTENSIVE=1: every clip)
#   scripts/test.sh ui                     full UI + performance suite (CI)
#   scripts/test.sh bench                  harness-free scroll smoothness benchmark
#   scripts/test.sh all                    everything (CI)
#
# On failure xcodebuild normally runs `simctl diagnose` for minutes (the
# simulator idles on its home screen meanwhile); that's off by default. The
# log, screenshot and .xcresult are still kept. COLLECT_DIAGNOSTICS=on-failure
# to turn it back on.
#
# Stopping: Ctrl-C, or `kill <pid>` (printed if you start a second run). Either
# tears down xcodebuild AND the app / UI-test runner inside the simulator.
set -euo pipefail
cd "$(dirname "$0")/.."

SIM_NAME="${SIM_NAME:-Apple TV 4K (3rd generation)}"
OS="${OS:-27.0}"
DEST="platform=tvOS Simulator,name=$SIM_NAME,OS=$OS"
DD="build/test"
OUT="perf-results/$(date +%Y%m%d-%H%M%S)"
PKG=Packages/JellyfinAppKit
LOCK="build/.test.lock"
BUNDLE=com.kristianfreeman.bumper

# ── Single run at a time ─────────────────────────────────────────────────────
# Concurrent runs fight over the simulator (each launches/terminates the app
# under the other) and wedge both.
mkdir -p build
if ! mkdir "$LOCK" 2>/dev/null; then
  holder=$(cat "$LOCK/pid" 2>/dev/null || true)
  if [[ -n "$holder" ]] && kill -0 "$holder" 2>/dev/null; then
    echo "Another test run is active (pid $holder). Stop it with: kill $holder" >&2
    exit 2
  fi
  rm -rf "$LOCK"; mkdir "$LOCK"                       # stale lock from a crashed run
fi
echo $$ > "$LOCK/pid"

# ── Teardown ─────────────────────────────────────────────────────────────────
booted_udid() {
  xcrun simctl list devices booted 2>/dev/null | grep "$SIM_NAME (" | grep -oE '[0-9A-F-]{36}' | head -1 || true
}

stop_sim_apps() {
  # The app and the XCTest runner live under the *simulator's* launchd: host
  # signals never reach them, so terminate them explicitly. $1: the
  # simulator (the TV's by default); $2 = all: every other booted one too.
  local udid="${1:-$(booted_udid)}"
  [[ -n "$udid" ]] || return 0
  xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
  # Bumper in any other booted simulator (iPhone, iPad) shares the Mac's
  # loopback: its mock server would hold port 8097 and the TV's can't start.
  if [[ "${2:-}" == all ]]; then
    for other in $(xcrun simctl list devices booted 2>/dev/null | grep -oE '[0-9A-F-]{36}'); do
      xcrun simctl terminate "$other" "$BUNDLE" >/dev/null 2>&1 || true
    done
  fi
  xcrun simctl terminate "$udid" "$BUNDLE.uitests.xctrunner" >/dev/null 2>&1 || true
  # xcodebuild's failure diagnostics (`simctl diagnose`) hang off the simulator
  # service, not our process tree, and can grind on for minutes.
  pkill -f "simctl diagnose" 2>/dev/null || true
}

# The simulator this run tests on, if any: the only one its teardown
# touches. (Every exit used to sweep every booted simulator, so a fast or
# phone run from another checkout killed the TV's app mid-test: "not
# running", no crash report.)
TIER="${1:-fast}"
used_sim() {
  case "$TIER" in
    fast|chaos|perf|unit) ;;
    phone) local dest; dest=$(phone_dest); echo "${dest#id=}" ;;
    *) booted_udid ;;
  esac
}

kill_tree() {
  local child
  for child in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$child"; done
  kill -TERM "$1" 2>/dev/null || true
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  local child
  for child in $(pgrep -P $$ 2>/dev/null); do kill_tree "$child"; done
  local sim; sim=$(used_sim)
  [[ -z "$sim" ]] || stop_sim_apps "$sim"
  rm -rf "$LOCK"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Run a step as a background child and `wait` for it: bash defers traps while a
# *foreground* child runs, but `wait` is interruptible — so Ctrl-C / kill act now.
step() {
  local t0=$SECONDS rc=0
  "$@" & wait $! || rc=$?
  echo "⏱ $1: $((SECONDS - t0)) s"      # where a run's time goes (build vs launch vs tests)
  return $rc
}

# Hang protection per kind of step (tree-killing; override with CAP=n).
CAP="${CAP:-}"
capped() { local t="$1"; shift; scripts/with-timeout.sh "${CAP:-$t}" "$@"; }

summarize() { grep -E '✔ Test run|✘|error:|Test [Cc]ase .*(passed|failed)|TEST (SUCCEEDED|FAILED)|measured' || true; }
need_vlckit() { [[ -d Vendor/VLCKit.xcframework ]] || scripts/fetch-vlckit.sh; }
need_project() { [[ -d Bumper.xcodeproj ]] || xcodegen generate; }

# ── Tiers ────────────────────────────────────────────────────────────────────
# swift test, debug. Its AppFeaturesTests are screens checked in-process (the
# real app model on the mock, pages in a hidden window, found and pressed by
# accessibility): see Tests/AppFeaturesTests/Harness/Screen.swift.
fast() { scripts/ui-lint.py || return 1; scripts/runtime-lint.py || return 1; need_vlckit; (cd "$PKG" && ../../scripts/with-timeout.sh "${CAP:-90}" swift test 2>&1) | sed 's/\x1b\[[0-9;]*m//g' | summarize; }

chaos() { scripts/runtime-lint.py || return 1; need_vlckit; (cd "$PKG" && ../../scripts/with-timeout.sh "${CAP:-90}" swift test --filter 'VLCPlaybackTests|LifecyclePrimitivesTests|PlanTranscodeTests' 2>&1) | sed 's/\x1b\[[0-9;]*m//g' | summarize; }

perf() { need_vlckit; (cd "$PKG" && ../../scripts/with-timeout.sh "${CAP:-180}" swift test -c release -Xswiftc -enable-testing 2>&1) | sed 's/\x1b\[[0-9;]*m//g' | summarize; }

unit() {
  need_vlckit
  (cd "$PKG" && ../../scripts/with-timeout.sh "${CAP:-180}" xcodebuild test -scheme JellyfinAppKit-Package -destination "$DEST" -derivedDataPath "../../$DD/pkg" -quiet 2>&1) | summarize
}

# Build the app + UI test bundle once; later runs reuse it with test-without-building.
# Debug for smoke (fast incremental builds); Release for the perf tier (`ui`).
CONFIG="${CONFIG:-Debug}"

build_for_testing() {
  need_vlckit; need_project
  capped 300 xcodebuild build-for-testing -project Bumper.xcodeproj -scheme Bumper -configuration "$CONFIG" \
    -destination "$DEST" -derivedDataPath "$DD/app" -quiet
}

# The newest available simulator with this name (no machine's ids in here).
# Resolved lazily so macOS-only tiers (`fast`, `chaos`, `perf`) never touch simctl.
sim_id() { xcrun simctl list devices available | grep -E "^    $1 \([0-9A-F-]{36}\)" | tail -1 | grep -oE '[0-9A-F-]{36}'; }
phone_dest() { echo "id=${PHONE_SIM:-$(sim_id "${PHONE_SIM_NAME:-iPhone 17 Pro}")}"; }

build_for_testing_phone() {
  need_vlckit; need_project
  capped 400 xcodebuild build-for-testing -project Bumper.xcodeproj -scheme BumperPhone -configuration "$CONFIG" \
    -destination "$(phone_dest)" -derivedDataPath "$DD/phone" -quiet
}

# The same cut-offs as the TV's: a stuck test fails in a minute, not ten.
phone_run() {
  mkdir -p "$OUT"
  local rc=0
  # shellcheck disable=SC2046                         # (workers' words are separate arguments)
  capped 600 xcodebuild test-without-building -project Bumper.xcodeproj -scheme BumperPhone -configuration "$CONFIG" -destination "$(phone_dest)" \
    -derivedDataPath "$DD/phone" -resultBundlePath "$OUT/phone.xcresult" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120 \
    -collect-test-diagnostics "${COLLECT_DIAGNOSTICS:-never}" $(workers) \
    "$@" 2>&1 | tee "$OUT/phone.log" | summarize || rc=$?
  [[ $rc -eq 0 ]] || why "$OUT/phone.xcresult"
  echo "log: $OUT/phone.log   results: $OUT/phone.xcresult"
  return $rc
}

# Test classes side by side, each worker on its own clone of the simulator
# (the mock's socket takes any free port: -mockPort 0). The tiers with
# several classes set how many (TIER_WORKERS); WORKERS=n overrides it, and
# WORKERS=1 runs one at a time on the simulator itself.
TIER_WORKERS=1
workers() {
  local n="${WORKERS:-$TIER_WORKERS}"
  if [[ "$n" -gt 1 ]]; then echo "-parallel-testing-enabled YES -parallel-testing-worker-count $n"
  else echo "-parallel-testing-enabled NO"; fi
}

# A tier's classes; `tier <test>` narrows them to that test (only the class
# that has it runs it).
only() { local c; for c in "$@"; do echo "-only-testing:BumperUITests/$c${ARG:+/$ARG}"; done; }
ARG="${2:-}"

ui_run() {
  mkdir -p "$OUT"
  stop_sim_apps "" all                                # clean slate (and port 8097 free)
  # Raw log kept for diagnosis. Each test is cut off at a minute (a stall
  # fails fast); the whole run at 15 (tiers have grown past 2).
  local rc=0
  # shellcheck disable=SC2046                         # (workers' words are separate arguments)
  TEST_RUNNER_PERF_ITERATIONS="${PERF_ITERATIONS:-1}" \
  capped 900 xcodebuild test-without-building -project Bumper.xcodeproj -scheme Bumper -configuration "$CONFIG" -destination "$DEST" \
    -derivedDataPath "$DD/app" -resultBundlePath "$OUT/ui.xcresult" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120 \
    -collect-test-diagnostics "${COLLECT_DIAGNOSTICS:-never}" $(workers) \
    "$@" 2>&1 | tee "$OUT/ui.log" | summarize || rc=$?
  [[ $rc -eq 0 ]] || why "$OUT/ui.xcresult"
  echo "log: $OUT/ui.log   results: $OUT/ui.xcresult"
  return $rc
}

# Why each test failed, from the result bundle: side by side, xcodebuild's
# log names the tests that failed but not what they said.
why() {
  xcrun xcresulttool get test-results tests --path "$1" 2>/dev/null | python3 -c '
import json, sys
def walk(node, test=""):
    if node.get("nodeType") == "Test Case": test = node.get("nodeIdentifier", node.get("name", ""))
    if node.get("nodeType") == "Failure Message": print("✘ " + test + ": " + node.get("name", ""))
    for child in node.get("children", []): walk(child, test)
for node in json.load(sys.stdin).get("testNodes", []): walk(node)' 2>/dev/null || true
}

case "${1:-fast}" in
  fast) step fast ;;
  chaos) step chaos ;;
  perf) step perf ;;
  unit) step unit ;;
  # shellcheck disable=SC2046                          # (only's words are separate arguments)
  smoke) TIER_WORKERS=3; step build_for_testing; step ui_run $(only SmokeTests HomeCardTests OnboardingTests TopShelfTests TabBarTests TabBarPlacesTests ScrollTests) ;;
  profile) step build_for_testing; step ui_run -only-testing:"BumperUITests/ProfileTests${2:+/$2}" ;;
  settings) step build_for_testing; step ui_run -only-testing:"BumperUITests/SettingsTests${2:+/$2}" ;;
  crawler) step build_for_testing; step ui_run -only-testing:"BumperUITests/FocusCrawlerTests${2:+/$2}" ;;
  player) TIER_WORKERS=3; step build_for_testing; step ui_run $(only PlayerTests PlayerSubtitleTests PlayerScrubTests) ;;
  queue) step build_for_testing; step ui_run -only-testing:"BumperUITests/QueueTests" ;;
  scroll) step build_for_testing; step ui_run -only-testing:"BumperUITests/ScrollTests" ;;
  tabs|sidebar) TIER_WORKERS=2; step build_for_testing; step ui_run $(only TabBarTests TabBarPlacesTests) ;;
  collection) step build_for_testing; step ui_run -only-testing:"BumperUITests/CollectionTests" ;;
  people) step build_for_testing; step ui_run -only-testing:"BumperUITests/PeopleTests${2:+/$2}" ;;
  search)
    # The search service, locally, answering without Workers AI.
    step build_for_testing
    (cd services/search && [[ -d node_modules ]] || npm install --silent)
    (cd services/search && exec npx wrangler dev --env stub --port 8787 >"$PWD/../../build/wrangler.log" 2>&1) &
    WRANGLER=$!
    for _ in $(seq 1 60); do curl -s -o /dev/null -w '%{http_code}' -I localhost:8787/v1/interpret | grep -q 204 && break; sleep 0.5; done
    step ui_run -only-testing:"BumperUITests/SearchTests${2:+/$2}"
    kill_tree "$WRANGLER" ;;
  one) step build_for_testing; step ui_run -only-testing:"BumperUITests/$2" ;;   # any TV UI test: one Class[/test]
  phone) step build_for_testing_phone
         if [[ -n "${2:-}" ]]; then step phone_run -only-testing:"BumperPhoneUITests/$2"
         else step phone_run -skip-testing:BumperPhoneUITests/CompanionTests -skip-testing:BumperPhoneUITests/PhoneScrollTests; fi ;;
  books) step build_for_testing; step ui_run -only-testing:"BumperUITests/AudiobookTests${2:+/$2}" ;;
  shots) step build_for_testing; SHOTS="$PWD/perf-results/shots"; rm -rf "$SHOTS"; TEST_RUNNER_SHOTS_DIR="$SHOTS" step ui_run -only-testing:"BumperUITests/PlayerShots" -only-testing:"BumperUITests/SettingsShots" -only-testing:"BumperUITests/HomeShots" -only-testing:"BumperUITests/BookShots"; echo "shots: $SHOTS" ;;
  ui) CONFIG=Release; step build_for_testing; PERF_ITERATIONS="${PERF_ITERATIONS:-5}" step ui_run ;;
  bench) step scripts/benchmark.sh ;;
  seek) step scripts/seek-bench.sh ;;
  device) step scripts/device-validate.sh; step scripts/device-start-bench.sh; step scripts/device-seek-bench.sh; [[ -s TestMedia/long/manifest.json ]] && step scripts/device-resume-bench.sh ;;
  all) step fast; step perf; step unit; CONFIG=Release; step build_for_testing; PERF_ITERATIONS=5 step ui_run; step scripts/benchmark.sh ;;
  *) sed -n '2,14p' "$0"; exit 1 ;;
esac

# Status: Bumper (Mac mini, `~/code/bumper`)
_Handoff written 2026-12-08 when moving this work from the Claude desktop app to the Claude Code CLI._

## What this is
Bumper is a native Jellyfin player for Apple TV, iPhone, iPad and Mac (GitHub: kristianfreeman/bumper). Nearly all of
the code is shared in `Packages/JellyfinAppKit`, and the app targets are thin shells. This checkout on the Mac mini
("workbench") has been used since Nov 3 for device testing, playback fixes and the 0.5.0 TestFlight release.
`CLAUDE.md` holds the working rules.

**The other checkout is on the laptop** (`~/Developer/stingray`, branch `music`). From Nov 8 to 9 it added music
playback and moved every screen onto a component kit. That work is not on `main`. See below.

## How the lines relate (read this first)
```
1daa88d  Merge branch 'redesign'  (Oct 26; where this checkout picked up on Nov 3)
 ├─ main (here): bbbcd12 → 0c1a772 → 26db0df → 70c1fb1 → 891a857 0.5.0 → b8f69c1 WIP (HEAD, pushed)
 └─ music (laptop, pushed today): music + gapless player, component kit, every screen on the kit (19 commits, to feac3c7)
      └─ fix-stale-tv-ui-tests: one WIP commit on top (UI test fixes)
```
- **`main` here is the released line.** 0.5.0 shipped from it to TestFlight. Its newest work is the subtitle WIP below.
- **`music` is the newest feature line, and it lacks everything on main since 1daa88d.** That covers the socket fix,
  the poster-card revert, the playback fixes and sweep, the 0.5.0 Home/CardLockup work and this WIP. Main in turn lacks
  music and the kit. Neither side has been merged into the other.
- **`music` still has the `OpenTile` expanding cards** that `0c1a772` reverted here. On Nov 14 the user saw them on the
  Living Room TV and asked about them. That TV was running a Nov 9 `music` build installed from the laptop. The mini
  session thought it was older 0.4.1 code, but `music` simply predates the 0.5.0 version bump. The mini then reinstalled
  main + the WIP there, so **the Living Room TV now has this checkout's build, not the kit build.** The iPhone still has
  the laptop's `music` build. The Bedroom TV's build is unclear.
- `redesign` is merged into 1daa88d and superseded. Its TV card look was reverted here at the user's request ("it looks
  bad… the poster stuff we had before was better").
- This clone has not fetched since the laptop pushed. Run `git fetch` to see `origin/music` and `origin/fix-stale-tv-ui-tests`.

## Where it stands (newest first)
- **Nov 14: Find Subtitles never adds a subtitle** (uncommitted; now in the WIP commit). The user said: "i never seem
  to actually get subtitles added". The TV log showed that picking a search result closed the panel and nothing followed.
  - **First fix.** The panel stays open with "Adding…", waits up to 30 s instead of about 6 s, and shows one of three
    reasons when it fails. Every step is logged. This covers the TV, the iPhone/iPad/Mac sheet, and the phone remote's
    view through `CompanionBridge`. The "auto subtitles logged as off" line is also fixed: it is now read 2 s later.
  - **User retest.** The server answered "done" in 96 ms, and then no subtitle appeared for 30 s. Jellyfin's
    remote-subtitle download swallows its own errors and returns success.
  - **Second fix.** For admin accounts, Bumper now reads the server's Activity Log (`/System/ActivityLog/Entries`, new
    `recentActivity` / `ServerActivity` in `JellyfinAPI/Endpoints.swift`). It shows the server's own failure reason with
    a likely fix: the OpenSubtitles daily limit, the plugin login, or a NAS write permission. It has tests
    (`SubtitleFailureTests.swift`).
  - **Status.** Fast tests pass, and the TV/iPhone/Mac builds succeed. It is installed on the Living Room TV. **Nobody
    has tried it on a real subtitle download.** The session ended asking the user to "Choose a found subtitle once
    more" and then read the log.
- **Nov 5: 0.5.0 released.** Build 202611042238 was uploaded for TV, iPhone/iPad and Mac and submitted to Beta App
  Review, with Friends & Family and What to Test filled in from the changelog. It was pushed as `891a857`. Signing needs
  an Apple account signed in to Xcode on the mini (see below).
- **Nov 4: Home and cards** (`70c1fb1`). Rows now show that they scroll, posters have a line under each title, and Home
  has a genre "spotlight". There is one shared `CardLockup` for every card type, and on the TV the whole card lifts 10%
  with the shadow only under the picture. The user approved this ("Looks good, commit").
- **Nov 4: TV cards back to posters** (`0c1a772`). This reverts the two Oct 26 redesign commits. `OpenTile` is gone, and
  Home's hero pick is back.
- **Nov 4: playback fixes and a library sweep** (`26db0df`).
  - `scripts/device-sweep.sh` launches the app once with `-sweep` and plays each kind of file for 3 s. The plays are
    quiet: nothing is reported to Jellyfin or shown in Now Playing. `SUBTITLES=1` also checks that subtitles are drawn.
    All 365 kinds of file in the library played except two.
  - Fixes: a local proxy fixes MKVs whose seek index VLC could not use (about 7% of MKVs, 47 of 49 fixed). Disc images
    (ISO/Blu-ray) now always go through the server. There is a fallback when the server can't transcode.
  - Still open: startup stalls of about 6 s on TrueHD/DTS-HD + PGS files, one damaged file, and one exact-timestamp VLC
    "buffer deadlock".
- **Nov 3: WebSocket sign-in** (`bbbcd12`). `/socket` now sends the auth header, logs the HTTP status when refused, and
  backs off up to 5 min.

## Uncommitted work saved in the WIP commit
`b8f69c1` on `main`, already pushed to `origin/main`, holds the Nov 14 Find Subtitles work above. It touches
`SubtitleSearch.swift`, `PlayerChrome.swift`, `TouchControls.swift`, `PlayerController.swift`, `CompanionBridge.swift`,
`JellyfinAPI/Endpoints.swift` and a new `Tests/AppFeaturesTests/SubtitleFailureTests.swift`. Its status:
- Built and unit-tested.
- Installed on the Living Room TV.
- **Not verified against the real server.**

The likely root cause sits on the server side, with three possibilities: the subtitle provider's limit or login, or the
NAS refusing writes. The new UI only reports that cause; it cannot fix it. Because the WIP sits directly on `main`,
consider amending or replacing it with a proper commit once it is verified.

## Open threads / next steps
1. **Verify Find Subtitles.** Pick a found subtitle on the Living Room TV, pull `trace.log`, read the Activity Log
   reason, and fix the server configuration it points to. Then turn the WIP into a real commit.
2. **Reconcile with `music`** (the laptop). Merge one way or the other. The kit move restyled every screen, so main's
   poster cards and `CardLockup` need re-doing as kit components. Do this in one checkout only, to avoid conflicting
   merges.
3. Startup stalls on lossless-audio + PGS files. Remuxing ISOs on the server would make them start faster (about 15 s
   today).
4. On Nov 4 Xcode's Apple account disappeared from the mini for unknown reasons. Check that it is signed in before the
   next `scripts/release.sh`.

## Branches & worktrees
Only `main` exists here (no other worktrees). `origin/home-0.4` is an old merged branch. Everything else lives in the
laptop checkout: `music`, `fix-stale-tv-ui-tests`, `redesign`, and the Oct worktrees.

## How to run / verify
- Fast tier: `CAP=600 scripts/test.sh fast`. On this machine the user's rule has been no simulator runs; tests use
  `-mock` only.
- Release builds: schemes `Bumper`, `BumperPhone`, `BumperMac`, into `build/device`. **Signed builds must run in the
  mini's desktop session** (a Terminal window on its screen), not over SSH. The SSH keychain is locked, so Xcode reports
  "No Accounts".
- Install: `xcrun devicectl device install app --device <id> build/device/Build/Products/Release-appletvos/Bumper.app`.
  Logs: `xcrun devicectl device copy from … --source Library/Caches/perf/trace.log`. Both TVs are paired with the mini.
  Ask before installing on the Bedroom TV.
- Library check: `scripts/device-sweep.sh` (`EACH=2`, `FROM=40`, `SUBTITLES=1`).
- Release: `scripts/release.sh` with App Store Connect key env vars (key on the mini under `~/.appstoreconnect/`). An
  Apple account must also be signed in to Xcode, because the key can't sign.

## Source sessions
| App session | Last active | Transcript id | `claude --resume` from |
|---|---|---|---|
| Bumper Dev NEW (ssh) | 2026-11-14 | 05605a52-54c6-4ce2-8aea-4a142635b372 | on the Mac mini, `/Users/kristian/code/bumper` |
| Bumper Development (laptop, music + kit) | 2026-11-09 | bc8b90fe-53ed-4dda-a4be-0912f2d51b4e | on the laptop, `~/Developer/stingray` |

The mini session started from a pasted Nov 3 handoff from the laptop session. Its memory on the mini
(`~/.claude/projects/-Users-kristian-code-bumper/memory`) holds the SSH-signing workaround and device notes.

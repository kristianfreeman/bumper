# Changelog

What changed in each Bumper release, written for the people using it. The
newest release is first. `scripts/release.sh` won't upload a version that
has no entry here, and the entry becomes the build's "What to Test" in
TestFlight.

## 0.9.4

Prevents mid-playback Apple TV and iPhone memory kills (Jetsam) and makes crash diagnostics capture the crashing session reliably.

Memory & playback stability
- Added a two-stage PlaybackMemoryGuard across Apple TV, iPhone, iPad, and Mac that monitors remaining OS memory headroom during all active playback (not only ASS subtitles): first flushing non-essential image, metadata, and thumbnail caches, then cleanly handing off from VLCKit to Apple's native out-of-process AVPlayer HLS (or recycling the player when offline/local) before tvOS/iOS Jetsam can terminate the app mid-movie.
- Fixed real-hardware memory headroom reporting when available memory hits zero, preserved active audio/subtitle tracks, playback rate, pause state, Picture in Picture, and server play sessions across automatic handoffs, and tightened tvOS remote streaming buffers and VLCKit teardown cleanup.
- Capped in-memory JSON caches, added memory-only cache purging on system memory warnings across all platforms, and fixed notification observer leaks in the player and caches.

Crash diagnostics
- Rotates the previous session's trace log on launch and traps native crash signals and uncaught exceptions (plus MetricKit payloads on iOS and macOS) so Send Crash Diagnostics in Settings always includes the crashing session's signal/backtrace, memory footprint, active playback telemetry, and pre-crash logs — even after Jetsam OOM kills or multiple relaunches.
- Highlights Settings → About as "Send Crash Diagnostics · Ready" whenever an unsubmitted crash snapshot is waiting, strips URLs, IPs, tokens, emails, and user paths, and enforces payload budgets so uploads never fail.

## 0.9.3

Fixed Home screen timeouts on busy Jellyfin servers and away-from-home launches across Apple TV, iPhone, iPad, and Mac.

Home loading & reliability
- Decoupled Home's first render (Continue Watching and Next Up) from `/UserViews` so playable rows appear immediately instead of timing out at 15 seconds when a Jellyfin server's library-view query is slow or backed up on SQLite.
- Deduplicated `/UserViews` into a single lightweight request (with a 30-second budget and short in-memory cache) instead of firing duplicate concurrent requests at launch, and removed the 30-query genre count storm and immediate background indexing that saturated Jellyfin on startup.
- Cut away-from-home failover from a stuck local address down from 15+ seconds to ~1–3 seconds (3 s fast local Phase 1 timeout, 800 ms local preference window, 3 s probes, macOS wake-from-sleep detection, and background network-change tracking) while rejecting loopback addresses reported by reverse proxies and tunnels.
- Fixed warm library-view cache hiding dead-LAN failover or 401 errors behind "Your Libraries Are Empty", fixed lingering loading skeletons above "Session Expired", kept the iPhone profile/Settings tab accessible while libraries load, and restored automatic sidebar/tab recovery after Local Network permission is granted on every platform.

## 0.9.2

Eliminated audio glitching across HDMI, soundbars, AirPlay, Bluetooth, and remote streams, plus automatic failover when picking a previously-used server.

Audio & remote playback
- Switched VLCKit permanently to hardware audio clock pacing (`:clock-master=audio`) so audio no longer crackles, resamples, or drops out over eARC soundbars, AirPlay/Sonos, Bluetooth, or remote internet jitter.
- Widened remote streaming buffers (3.5 s network cache + 12 MiB proxy buffer on Apple TV/Mac, 8 MiB on iPhone/iPad) so high-bitrate 4K HDR / E-AC-3 Atmos episodes play smoothly over residential internet links.
- Added a real-time audio-glitch watchdog that monitors lost and silent audio buffers and automatically hands off to Apple's native AVPlayer HLS stream if a remote direct-play stream ever drops audio.
- Fixed audio session initialization order so multichannel receiver/soundbar capabilities are detected accurately at launch, added recovery after Siri/call interruptions and media-service resets, avoided interrupting background audio when opening Bumper on iPhone/iPad, and fixed AirPlay/Sonos route changes resetting resume points to 0:00.

Onboarding & diagnostics
- Fixed timeouts when picking a "Used before" server while away from home: Bumper now probes all saved Local and Remote addresses automatically before opening sign-in.
- Added Send Diagnostics directly on onboarding connection errors (with scrollable layouts on Apple TV, iPhone, iPad, and Mac), fixed Siri Remote focus on playback error overlays, and included anonymized audio buffer & route health in diagnostic snapshots.

## 0.9.1

Fixed an infinite sign-in loop on new Apple TV and device installations when signing in automatically from iCloud.

Sign-in & onboarding
- Fixed a loop where new devices on an existing iCloud account repeatedly flashed between Server Discovery and "Signing in as … from your other devices" because switching to the progress view cancelled the in-flight iCloud sign-in task.
- Added a Sign In Manually option (and Menu/Back support on Apple TV) on the iCloud sign-in screen so you can skip automatic sign-in at any time, bounded server probe timeouts when a synced address is unreachable, and prevented signing out from racing with iCloud removal.

## 0.9.0

Automatic home/remote server failover, black-screen playback recovery, smarter offline error handling, and one-tap field diagnostics.

Connectivity & failover
- Bumper now remembers both your home network (Local) and internet (Remote) server addresses per Jellyfin server, syncs them across your devices via iCloud, prefers your fast home LAN when reachable, and switches to your remote address automatically when you're away from home or switch networks.
- Fixed false-positive "Local Network access" errors when away from home by probing actual OS permission denial, and added inline Add Remote Address / Change Address, Sign In Again (for expired sessions), and Downloads recovery actions right on unreachable screens.
- Added Server Addresses management in Settings on Apple TV, iPhone, iPad, and Mac so you can view, add, switch, auto-detect, or remove saved server addresses without signing out.
- Fixed Music, Audiobooks, Person, and Collection pages showing misleading empty states (or wiping caches) when offline or facing server errors — they now preserve cached content and offer Try Again.

Playback & reliability
- Added a runtime black-screen watchdog in VLCKit and PlayerController that detects audio advancing with zero displayed video frames, retries in software decode, and falls back to server HLS when remote direct play fails to render video.
- Fixed on-device local fuzzy Search being delayed behind remote smart-search warm-up, fixed a startup race where a transient nil session could clear the search index, and fixed Home Phase 2 refreshes re-adding items you just marked watched or removed from Continue Watching.

Diagnostics
- Added user-initiated Send Diagnostics in Settings → About and on playback failure screens (Apple TV, iPhone, iPad, Mac) to upload anonymized playback/connection logs with zero passwords, tokens, hostnames, or IPs and return a short reference code.

## 0.8.0

Per-profile accounts on Apple TV and across all devices, plus a return to the default system font.

Profiles & accounts
- Apple TV profiles in Control Center now keep each person's sign-in, preferences, caches, iCloud sync, and Top Shelf completely separate, while remembering configured Jellyfin server addresses so other family members don't have to re-type remote URLs.
- User preferences (theme, custom accent, subtitles, hidden libraries, Continue Watching window, spoiler hiding, theme music, audiobooks), library order, per-show track memory, queues, and disk caches are now isolated per Jellyfin account across Apple TV, iPhone, iPad, and Mac.
- Added an Add Account option in Settings on every platform so you can keep multiple Jellyfin profiles signed in and switch between them without signing out.

Typography
- Reverted display headings back to the default system font (San Francisco) across every platform.
- Replaced the serif initials in profile monograms with clean SF Rounded initials.

## 0.7.5

Fixed Apple TV Settings scrolling and multi-section list navigation.

Apple TV
- Fixed scrolling on Settings (and other multi-section list pages) on Apple TV, where pressing Down skipped Libraries, Subtitles, and Picture and Sound and got trapped on Look so you couldn't reach Audiobooks or About (including Performance Overlay).

## 0.7.4

More reliable remote video playback and no background video drain.

Remote playback
- Fixed crashes, freezes, and premature stops during remote video playback: the local stream proxy no longer drops paused or buffered streams after 20 seconds, uses half as much in-flight memory per connection, recovers its local port after backgrounding, and cancels upstream connections immediately when you stop or back out.
- Fixed a crash risk when stopping or switching away from VLCKit by keeping the video surface alive through serialized teardown and releasing it on the main thread, and eliminated continuation leaks on cancel, seek, reopen, and scrubbing.
- Fixed backing out of a slow-starting remote video from spawning an invisible server HLS transcode in the background, and stopped ASS/PGS subtitles or HLS errors from bouncing a working server fallback right back to broken raw VLC direct play.
- Stopped spawning extra parallel VLC thumbnail streams while scrubbing remote videos without trickplay.

Background playback
- Video now pauses immediately when Bumper goes to the background (and cancels still-loading remote streams) instead of decoding video in the background, and automatic inline Picture in Picture on leaving the app is off. Music and audiobooks keep playing in the background as before.

## 0.7.3

Bolder display typography, live list updates, and an instant A–Z letter selector.

Typography
- Page titles, section headings, and detail masthead titles now use Geologica in heavy Black and ExtraBold weights with tight display tracking, bundled offline across Apple TV, iPhone, iPad and Mac while keeping body text, cards, lists, controls and metadata in the system font.
- Covers Latin, Vietnamese, Cyrillic and Greek natively in Geologica, falling back cleanly to system fonts for Japanese, Chinese, Korean, Arabic, Thai and Hindi with no missing-glyph boxes.

Live list updates
- Marking an item watched/unwatched, removing it from Continue Watching, starting over, or toggling a favourite now updates Home, library rows, filtered grids (Unwatched, Favourites, Continue Watching), detail pages and Search immediately without waiting for a reload or losing your scroll position.
- Quiet background refreshes preserve your loaded window and stop scrambling Random lists.

Letter selector
- Fixed A–Z letter jumping across All Movies, All Shows, Music grids, Song lists, and Playlists so picking or scrubbing any letter jumps straight there in a single server request, falls back to the nearest available letter, and hands focus cleanly to the first matching item on Apple TV.

## 0.7.2

Remote playback starts fast and reliably, especially on Apple TV over the internet.

Remote playback
- Remote direct-play streams in VLCKit now run through Apple's native networking stack (TLS 1.3, HTTP/2 and HTTP/3, IPv6/IPv4 racing, and warm connection reuse across Range seeks) instead of VLC's built-in HTTP/TLS client, fixing the 20-second "It took too long to start" timeouts over remote servers and reverse proxies.
- MKV seek-index checks now happen inline on the first bytes of the stream for remote files, removing an extra pre-open network round-trip.
- Stopped holding remote Apple TV starts on `:start-paused` (and skipped it whenever tvOS Match Content is off), so remote videos begin playing immediately instead of stalling on a pause transition.
- Tuned remote VLC caching and prefetch thresholds with automatic mid-stream HTTP reconnects, and made early stream open failures fail immediately instead of hanging until timeout.
- Added automatic fallback to server HLS when remote direct play fails (unless transcoding is disabled) and fixed stale failed prewarmed plans from blocking playback.

## 0.7.1

Faster everywhere — especially over the internet — plus reliable remote playback.

Remote performance and loading
- Home paints Continue Watching and Next Up as soon as the first request returns, instead of waiting for New Movies, New Episodes, New Shows and Playlists behind it.
- Background work (Discover previews, genre counts, library counts, search indexing, Top Shelf, theme lookups, playback reporting and speculative prewarms) no longer stalls visible posters from loading, and visible artwork fetches run with higher concurrency.
- Eliminated the 20–35 per-genre server count storm on Home and Library screens by answering Discover counts and preview posters locally from the on-device library index when available, caching genres, and trimming Discover preview queries from 24 items down to 6–8.
- Smaller, faster artwork over the internet: requests WebP images (quality 82) instead of full JPEGs and uncompressed PNG logos, drops unused overview/genre fields from Home rows, and aligns detail-page backdrop/logo prefetches with the exact sizes shown on screen so prefetches actually hit the cache.
- Music and Audiobook libraries now load with 3 parallel requests and a single cached fetch instead of 10-query waterfalls or double 2,000-item downloads, and show pages load seasons, Next Up and episodes in parallel.
- Coalesced Home and Library reloads and added a foreground-refresh cooldown so launching the app no longer fires duplicate full reloads.

Remote playback
- Fixed long hangs and crashes when starting MKV movies over the internet: lowered VLC's remote linear-seek threshold from 64 MiB to 1 MiB (so seeks issue HTTP Range requests instead of downloading 64 MB linearly over WAN) and trimmed remote prefetch memory from 128 MiB to 32 MiB.
- Made the MKV SeekHead probe stream-bounded and 4 s-capped so a remote proxy that ignores Range headers can never buffer a multi-gigabyte file into RAM or OOM the app, and fixed a delegate concurrency race in the local relay.
- Stopped pre-opening paused VLC streams remotely on focus and stopped forcing `:start-paused` on iPhone, iPad and Mac where no TV HDMI mode switch is needed.
- Stopped VLC teardown from blocking the main thread on stalled remote sockets (preventing watchdog crashes on timeout or exit), and reduced decoded-image memory caps on iOS/tvOS with automatic clearing under memory pressure.

## 0.7.0

Instant, forgiving search across all of your libraries, on Apple TV, iPhone, iPad and Mac.

Search
- Your library is indexed on the device, so titles appear as you type instead of waiting on the server.
- You don't need an exact match any more: partial prefixes, missing hyphens or punctuation ("spiderman", "walle", "its always sunny"), reordered words, acronyms ("lotr") and minor typos ("shawsank", "interstelar") all find the right title, and adding a year ("batman 1989") puts that release first.
- Single-letter titles ("M", "9") work too.
- Search now finds actors and directors (People), music artists, albums and songs, audiobooks, and your downloaded items offline.
- Results appear as each part arrives, so episodes never hold up movies, shows or people.
- Plain-word search ("funny 80s films I haven't seen", "my favourite sci-fi movies", "under 75 minutes") runs in parallel on Cloudflare Workers AI (Clef 2.0) and matches your library's own genre names straight away.

## 0.6.0

Discover and Music. Home and the libraries are rebuilt around Discover, and your Jellyfin music plays in Bumper.

Home and libraries
- Home starts with Queue, Continue Watching and Next Up. Below them is Discover: Because You Watched, new films and shows, genres, collections, decades and Highest Rated, one line each with three posters. Tap a line to see all of it.
- Discover shows straight away when you open the app, from your last visit, and updates as you look.
- A library opens on its Continue Watching, then All Movies or All Shows (A to Z, with filters), then its own Discover lines.
- Continue Watching uses posters, like Next Up.
- Long A to Z lists have letters down the side. Tap one, or run a finger down them, to jump.
- Pages show grey placeholders while they load, not a blank screen.
- The spotlight and the background colour that followed focus are gone.

Music
- Each Jellyfin music library has albums, artists, genres and songs. On a phone they're lists, as in Apple Music.
- Songs play back to back with no gap. There's Shuffle, Repeat, Play Next, Add to Queue, Up Next and a sleep timer.
- Music keeps playing while you browse. On iPhone and iPad a bar above the tabs brings it back, on the Mac a bar at the bottom of the window, and on Apple TV the Now Playing button on the music pages.
- Now Playing has the album's colour behind the cover. On a phone, pull it down to close it.
- Artists have round pictures and their top songs. On a wide screen, songs run in two columns.
- Downloads on iPhone, iPad and Mac: download an album or a song and it plays with no connection. Saved songs have a small arrow, and are under Downloaded and on the Downloads page.

iPhone, iPad and Mac
- On an iPhone your picture is a tab, in place of More. It holds your profile, Downloads, Settings, Switch User and the libraries that don't fit in the tab bar.
- On an iPad or an open iPhone Duo, the tab bar holds every library and opens into a sidebar with you at the top. The tabs change as you fold or open the Duo.
- On an open iPhone Duo, Now Playing puts the cover on one side of the fold and the controls on the other.
- An audiobook's page fits a phone. Play used to be off the bottom.

Speed
- Pictures load for what's on screen first and stop for cards you've scrolled past, so opening an artist or a film mid-scroll no longer waits behind dozens of them.

## 0.5.0

- Fixed: some films and episodes couldn't be continued partway in, or
  scrubbed far — "It took too long to start." About one MKV in fifteen
  lists its index in an order VLC reads wrongly (often older rips); Bumper
  now puts it in order as it plays, without your server converting
  anything.
- Blu-ray and DVD disc images (.iso) play: your server reads the film out
  of the disc. A 4K disc image can take 15 seconds to start.
- A server that can't convert video (many NAS boxes): what Bumper would
  have asked it to convert now plays as it is after 12 seconds, instead of
  never starting — interlaced HEVC, Dolby Vision in MKV. With Disable
  Transcoding on, it plays that way at once.
- Rows on Home and in the libraries (New Movies, New Shows, a genre, the
  Queue) show the edge of the next card at the end, so it's plain there's
  more to the side.
- Genres, decades and collections are rows of posters, with a line under
  each title written from what's in it: "142 films, from Heat to Prisoners
  · mostly the 90s", "6 films, 1979 to 2017 · 2 you haven't seen".
- Every few rows, a spotlight: one film from the row below across the
  whole page — its picture, its title, a line of what it's about, and
  Play. Something you haven't seen, and never the same one twice.
- Apple TV: every card — posters, wide cards, cast, audiobook covers —
  zooms with its name as one when focused, in the same motion, instead of
  the name sliding down on its own.
- Themes no longer glow round a focused card (it read as a box round it):
  every theme lifts it the Apple TV's own way.

- Apple TV with AirPlay speakers: an episode that got ready ahead of Play
  no longer starts skipping with no sound.
- A show remembers your subtitles and audio: switch on English SDH, or off,
  or Japanese audio, and the next episode starts the same way.

- Fixed: after a pause or a skip, an episode could stop and never start
  again — most often with AirPlay speakers. Bumper took the wait for the
  stream to refill as the picture failing, and opened the episode again
  in a way that didn't start. Now it only does that when a file has never
  shown a frame, and if the player ever gets stuck it starts a fresh one
  from the same place.
- Finishing or leaving something updates where you are in it on Home, in
  the libraries and on the show's page straight away, and watching on
  another device (or in Jellyfin) updates them too.

- Settings → Help & Support opens playbumper.com/support (on the Apple TV,
  the address to visit), and Source Code opens the code on GitHub.

- Fixed: a film could start again from the beginning partway through —
  after a long pause, or when Bumper switched how it decodes the picture
  or where the sound goes. It now carries on from where it was.
- Apple TV scrubbing, closer to Apple's own player: a swipe moves the
  playhead less, and the same for a quick flick as a slow one; circling a
  finger on the remote's ring moves it finely (a turn is about a minute);
  and after Select, clicks skip from the new place instead of starting
  another scrub.

## 0.4.1

- Watching from a server over the internet (family on your server): the
  sound no longer cuts in and out and subtitles keep time. Bumper keeps
  four seconds of the film ahead instead of half a second.
- A new show or film on the server turns up on Home and in the libraries
  within seconds, and coming back to the app shows what's been added
  meanwhile (the Apple TV keeps it open for days).
- iPhone: when Bumper can't look for your Apple TV (Local Network is off
  for it in Settings), it says so, with Open Settings; still finding
  nothing after a few seconds, it lists what to check.

## 0.4.0

- Home and the Movies and Shows pages are made of rows, Netflix style, and
  far more of them: every collection, the genres you have most of,
  Because You Watched, Highest Rated, Films You Haven't Seen, Something
  Different, your favourites, and on Movies and Shows the decades too.
  Each row scrolls sideways through all of it and ends in View all.
- Rows load and are built as they come into view, so a long page costs
  nothing until you get there (smooth on a 2017 Apple TV), and a row with
  nothing in it isn't shown.
- Apple TV: holding Left to run back along a row stops at its start
  instead of running into the sidebar, and back from the sidebar focus
  returns to the row you left, not the top of the page.
- Home's pick is the top of the page, not all of it: Continue Watching and
  the next row show beneath it.
- Movies and Shows: Continue Watching from that library leads the page,
  and All Movies (All Shows) is a button by the title that opens every
  one, A to Z, with its filters.
- Fixed: pressing Play after a long pause (overnight, say) said the film
  was over. Bumper now opens it again where you were, and a stream that
  drops part-way picks up from the same place instead of ending.
- Back from a recommendation, a person or an episode, a page stays where
  you were instead of jumping to the top.
- Audio & Subtitles on a film's or episode's page: choose them before you
  play, and Play, Resume and Start Over use them.
- Apple TV player: Down is Info, centred under the timeline. Its panel
  stays one height on every tab, Playback's rows scroll inside it, and
  Info's words aren't cut short.

## 0.3.0

Home
- Home opens on one pick, nearly the whole screen: what you'd most likely
  carry on with now (your queue, something nearly finished, the next
  episode), with Play ready — "Resume · 18m left" and Start Over when
  you've started it. An episode shows its show's logo and which episode it
  is; Go to Episode opens it. Along its foot, a list of five: moving along
  it brings each one up, and selecting it plays. Late at night the short
  ones come first.
- Below it, Continue Watching, Next Up and the rest are rows of their own,
  one row each, sideways, so the page is far shorter. Next Up shows the
  shows' posters with their names.
- Every row's title sits the same distance above its cards, and a row
  scrolled along comes to rest under its title.
- Continue Watching only keeps what you've played lately: Settings → Keep
  in Continue Watching (a week, a month, or forever). Anything older still
  resumes from its page.
- In a thing's menu: Remove from Continue Watching (on all your devices,
  until you play it again), Start Over Next Time, and Start Over (which
  was Play from Beginning).
- Marking something watched updates Home and your libraries at once.
- Hidden libraries stay off Home's new rows too.

The player
- Apple TV: a new player, without the row of icons. Up and Down bring up
  the controls, and press again: Up is Audio & Subtitles (both lists side
  by side, and Find Subtitles); Down is More along the bottom: Info, Up
  Next (when you've lined something up) and Playback (the sleep timer,
  Speakers when it's on, and a reminder that your iPhone can control it).
  Left and Right skip 10 seconds; during an intro Right skips it.
- iPhone, iPad and Mac: the same in their own form: one Audio & Subtitles
  menu, and More in a sheet or in the panel beside the picture. Forward
  skips 10 seconds, as Back does, and so does the → key.
- At the credits: Keep Going (it counts down, and moving the remote stops
  it), the next episode of another show, Something Different, or Done for
  Tonight, each with how long it is and when it would end. Keep the
  Credits lets them roll.
- Chapters are gone from the player.
- Settings → Speakers Button: the system's speaker picker in the player
  (AirPlay speakers, a HomePod, the TV), so no trip to Control Center.
  Off unless you turn it on, and set per device.
- Play Untracked is gone for now.

Apple TV
- The places are in the system's sidebar (press Menu or swipe left from a
  page), with you at its top; your profile page is in Settings.
- Browsing, the background takes the focused thing's colours at once,
  instead of fading in its picture.
- Collections and libraries show their cards' places while loading, with
  no flicker.
- A show's page puts focus on Play, and up from the episodes lands on it.
  The season bar, episodes and cast stop at the page's right margin, and a
  long-running show's seasons scroll inside the bar.
- Cast pictures: no line across the top when one lifts, and names move
  down with it.
- Playlists' pictures fill their cards without stretching.
- Sound on AirPlay speakers (a Sonos, a HomePod): no more sound cutting in
  and out, and no black picture at the start until you skip.

Settings
- Libraries: Show All and Hide All, and a line saying what's left when
  every library is hidden.
- Choosing a subtitle size, font or style keeps focus on that setting.
- Tidied: the Player choice is under About, the Speakers Button under
  Picture and Sound, and Find Missing Theme Songs only shows while theme
  music is on.

Search
- Films, shows, playlists, collections and videos come before episodes,
  and a show is found by its name ("21" finds the film, "Simpsons" finds
  "The Simpsons").

Mac
- Resizing the window is smooth: pages lay out in steps while you drag and
  nothing re-lays out under the player.

## 0.2.1

- Fixed: playback could stop and close Bumper partway through episodes
  whose subtitles have heavy styling (typeset signs, karaoke in anime
  openings), most often on the 2017 Apple TV 4K. When memory runs low,
  Bumper now switches to plain subtitles for the rest of the episode and
  keeps playing, with a short note on screen.
- iPhone held upright: play, skip and the timeline sit on the video again;
  tap the picture to show or hide them.
- iPhone on its side: the picture stays full screen, with no split button.

## 0.2.0

- Picture in Picture on iPhone and iPad, from the PiP button or by leaving
  the app while a video plays; on the Mac for MP4 files.
- Cast and crew: pick an actor or director to see their page and what of
  theirs is in your library.
- Trailers and extras (behind the scenes, deleted scenes, featurettes) on a
  film's page.
- Chapters: marks on the timeline, the chapter's name while scrubbing, and
  a list to jump between them.
- A message while a slow file gets going ("Getting to 42:10…"), instead of
  a spinner on a black screen.
- iPhone and iPad held upright, and tall Mac windows: the video sits on top
  with the details, chapters and queue below. On iPhone Duo the split
  follows the fold.

## 0.1.0

The first TestFlight release, for Apple TV, iPhone, iPad and Mac.

- Plays your Jellyfin library directly, without the server converting it:
  Apple's player for what it handles, VLCKit for everything else (MKV, AVI,
  HEVC, AV1, DTS, TrueHD, ASS and PGS subtitles, and more).
- Home and libraries as collections with a line of copy each, and pages you
  can narrow by genre, decade, rating, length or when it was added.
- Search in plain words, subtitles found for the exact file, a Queue with a
  finish time, and Untracked playback that leaves your progress alone.
- Downloads on iPhone, iPad and Mac.
- Your phone as a remote for Bumper on your Apple TV.
- Sign in once: other Apple TVs on your iCloud account sign themselves in,
  and your settings follow you.
- Top Shelf, frame-rate matching and a sleep timer on the Apple TV.

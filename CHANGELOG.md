# Changelog

What changed in each Bumper release, written for the people using it. The
newest release is first. `scripts/release.sh` won't upload a version that
has no entry here, and the entry becomes the build's "What to Test" in
TestFlight.

## Unreleased

- Home and the libraries are quicker and calmer: what you'd carry on with
  (Queue, Continue Watching, Next Up) stays as rows, and everything else is
  a Discover list — Because You Watched, what's new, genres, collections,
  the decades, Highest Rated — a line each with three of its posters and a
  line about it, opening the whole set as a grid. Many more ideas fit on a
  screen, and the lines show at once on the next launch.
- A library opens on All Movies (or All Shows), A to Z with its filters,
  then its Discover lines. Music, audiobooks, search, downloads, playlists,
  people and your profile are built the same way, on every device.
- The spotlight and the background that changed colour with focus are
  gone; nothing on a page you scroll draws a shadow or a blur.
- Music: your Jellyfin music libraries get a tab, with albums, artists and
  genres. Songs play back to back with no gap between them, so live albums
  and mixes run straight through. Shuffle, Repeat, Play Next, Add to Queue,
  Up Next and a sleep timer are all there. Music keeps playing while you
  browse: on iPhone, iPad and Mac it sits above the tabs, and on Apple TV a
  Now Playing button on the music pages takes you back to it.
- Music downloads on iPhone, iPad and Mac: Download on an album (or
  Download in any song's or album's menu) saves its songs on the device,
  each marked with a small arrow. Saved songs play from the device, with
  no connection, and lead the music library under Downloaded; they're also
  on the Downloads page. Songs come down as they are (MP3, AAC, FLAC,
  ALAC), and anything else as your server's AAC.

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

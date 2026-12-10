# UI primitives

Every screen in `AppFeatures` is built from these, and nothing else lays
out a page. Each sets its own sizes per device (TV, Mac, iPad, iPhone) in
one place, so a screen never picks a size, a column count or an effect of
its own. `scripts/ui-lint.py` holds screens to this, and it runs before the
fast tests (`scripts/test.sh fast`).

## Why

Browsing on a 2017 Apple TV was slow because pages kept adding their own
machinery: full-screen layers that followed focus (the colour wash, a
spotlight's backdrop), rows of big pictures for every idea, shadows and
blurs on things that move, and per-page sizes that made every page a little
different. Lists and grids built on the system's own scrolling and focus
are fast by construction: fixed sizes, small pictures, nothing behind them
moving, nothing for a focus move to recompute.

## The primitives

| Primitive | What it is | Used for |
|---|---|---|
| `Page` | A title (and a line under it), then sections, in one vertical scroll over the theme's background | Every browsing page |
| `PageSection` | A heading (and a line), then what it holds | Parts of a page |
| `Line` | Something at its start (a symbol, three posters, a picture, a track number), a name, a line under it, a value, a chevron | Discover, music's places and songs, a page's libraries, menus of places |
| `LineList` | Lines down the page; two across on a wide page | Any list |
| `PosterStack` | Three small posters, fanned | A Discover line's preview |
| `CardGrid` | Cards of one `CardKind`, as many across as the kind allows | A set of titles, albums, episodes, results |
| `CardRow` | Cards sideways, the next one's edge showing | Only what you act on now: Continue Watching, Next Up, the Queue, a title page's episodes, cast and extras |
| `Masthead` | A page about one thing: its picture, name, lines, actions | An album, an artist, a book |
| `TitleMasthead` (+ `TitleHeadline`, `TitleProse`, `Badges`) | The top of a title's page: its logo, what it is, a few lines, what you can do, at the foot of the first screen over `Page(backdrop:)` (a band of art on an iPhone) | A film, a show, an episode |
| `TitleArt` | A title's logo, else its name in type | A title page |
| `Facts` | "2019 · R · 2h 4m · ★ 7.4 · Crime": one separator, one order, one way to write a runtime (`Facts.join`, `Facts.runtime`) | Anywhere a title is described |
| `EmptyState` | Nothing here: a symbol, what's missing, what to do | No results, can't reach the server, an empty library |
| `WaitingLines`, `WaitingCards`, `PictureWell` | What's coming, at its real size and shape, still; the one fill where a picture will be | A page before its things arrive |
| `TabStrip` | One of a few, as the system's top tabs look | A show's seasons |
| `ControlRow` | Buttons in a line | A page's actions |
| `ScrollingControlRow` | Controls that may run past the edge, scrolling sideways | Filters, theme swatches, profiles at sign-in |
| `TileGrid` | Small tiles filling the width | Profile numbers, theme previews |
| `Panel`, `Meter` | A block of information (focusable on the TV); a bar of how much | Profile panels |
| `NowPlayingCover`, `NowPlayingTitles`, `ProgressTrack`, `TransportButton` | Now Playing's pieces, for music and books alike | Now Playing |

Cards are `CardLockup` and the cards built on it (`PosterCard`,
`LandscapeCard`, `SquareCard`, `PersonCard`): every card lifts the same way.
`CardKind` (poster, wide, square, portrait) says how each kind is sized on
each device. The system's own `List` and `Form` are primitives too
(Settings, sheets).

## The tokens (`Tokens.swift`)

Below the primitives, a small vocabulary every screen and primitive speaks,
so things line up on one rhythm and move one way:

- **Type**: a `Font` token by role — `.pageTitle`, `.sectionTitle`,
  `.lineTitle`, `.lineSubtitle`, `.detailText`, `.smallText`, `.labelText`,
  `.fineText`, the cards' and `.statValue`; symbols at `.symbolSmall`,
  `.symbol`, `.symbolLarge`; over the picture, `.overlayTitle`,
  `.overlayDetail`, `.overlayValue`, `.overlayClock` (`Overlay.swift`). The
  small-text tokens use tabular figures, so counts and times line up.
- **Space**: `Space.xxs` 2 · `xs` 4 · `s` 8 · `m` 12 · `l` 16 · `xl` 24 ·
  `xxl` 32 · `xxxl` 48 · `huge` 64. Sizes that grow with the screen live
  in the primitives' metrics.
- **Radius**: `Radius.small` 6 · `medium` 14 · `large` 24, and
  `theme.cardCornerRadius` for cards.
- **Dim**: `Dim.wash` · `trace` · `tertiary` · `secondary` · `strong`;
  text colour from the theme (`primaryText`, `secondaryText`, `tertiaryText`).
- **Motion**: `Motion.focus` (a card lifting, a button lighting),
  `Motion.change` (something on screen changing), `Motion.crossfade` (one
  picture becoming another), `Motion.tracking(s)` (a value following time).
- **Truncation**: `Truncation.line` 1 (a name in a line), `.name` 2 (a
  card's name), `.prose` (a description).

Full-screen media have their sizes in one place too: `NowPlayingMetrics`,
`OverlayMetrics`, `TouchMetrics`, `EndCardMetrics`.

## The rules (enforced by `scripts/ui-lint.py`)

- **layout**: no `LazyVGrid`, `LazyHGrid`, `LazyVStack`, `LazyHStack` or
  `ScrollView(.horizontal)` in a screen. Use the primitives above.
- **effects**: no `.shadow`, `.blur`, materials, `.glassEffect`,
  `.drawingGroup`, `.compositingGroup` or `.mask` in a screen.
- **geometry**: no `GeometryReader` in a screen; read `\.pageWidth`.
- **type**: no `.font(.system(size:))` in a screen; use a `Font` token
  (`.pageTitle`, `.sectionTitle`, `.lineTitle`, `.statValue`…).
- **device**: no `Platform.isTV ? <number>` in a screen; sizes live in
  the primitives' metrics (`PageMetrics`, `LineMetrics`, `CardKind`…).
- **wash**: no background that follows focus (`ColorWash`,
  `TrackedBackdrop`) on a browsing page.
- **style**, **space**, **radius**, **dim**, **motion**: no system text
  style, raw padding or stack spacing, raw corner radius, raw opacity or
  raw animation curve — a token. These hold everywhere, the primitives and
  full-screen media included.
- **state**: no spinner or `ContentUnavailableView` on a page:
  `WaitingLines`, `WaitingCards`, `EmptyState`.

A line that must step outside a rule says why beside it:
`ProgressView()      // ui-lint: allow state — sign-in, not a page`.

Full-screen media (the video player, Now Playing for music and books, the
cast sheet, debug overlays, sign-in) are pictures, not pages to browse: the
linter's `MEDIA` table exempts each from the layout rules it needs (effects,
geometry), with why. They still use the primitives for lists and rows, their
sizes are in their metrics, and they speak the tokens.

A new need is a new primitive (or a new case of one) here, with its sizes
for every device, not a one-off in a screen.

## How pages are put together

- **Home**: your Queue, Continue Watching and Next Up as `CardRow`s, then
  Discover: a `LineList` of `DiscoverLine`s (Because You Watched, what's
  new, genres, collections, Highest Rated…), each opening its set as a
  `CardGrid` page.
- **A library**: Continue Watching from it, then a list: All Movies (A to
  Z, with filters), then its Discover lines.
- **Music**: Artists, Albums, Songs, Genres, Downloaded as lines, Shuffle
  All, then Recently Added as covers — Apple Music's way, on every device.
- **A set** (a Discover line, View all, a genre): `Page` + filters +
  `CardGrid` of the kind its items are.
- **A title**: `Page(backdrop:)` + `TitleMasthead`, then its episodes
  (`TabStrip` over a `CardRow`), extras, cast and More Like This as rows.
- **Settings**: on the TV, `PageSection`s of `LineList`s — a setting's
  name and what it does, its value at the end, as the TV's own Settings;
  elsewhere the system's `Form`.

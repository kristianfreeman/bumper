# Bumper

A native Jellyfin player for Apple TV, iPhone, iPad and Mac. Nearly all code
is shared in `Packages/JellyfinAppKit`; the app targets (`App/` for the TV,
`iPhone/`, `Mac/`, `TopShelfExtension/`) are thin shells.

## Every change works the same on every platform

The TV, iPhone, iPad and Mac apps are one app. A change made for one of them
is made for all of them, in the same change:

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

## The component kit

Screens are built only from the kit (`DesignSystem`). A screen doesn't set
its own sizes, fonts, colours, corners, opacities or button styles, branch on
the platform, or define its own rows, cards, pills or panels.

- A look the kit doesn't have becomes a parameter of a kit component, with a
  knob and a preset in its story (`DesignSystem/Kit/KitStories.swift`). A new
  component gets a story in the same change.
- `scripts/kit-lint.py` (in the fast tier) fails a change that adds styling
  to a screen. The baseline (`scripts/kit-baseline.json`) only goes down:
  after moving screen code onto the kit, `scripts/kit-lint.py --update`.
- See the kit: `-kit` opens the catalog on any device (live, with knobs);
  `scripts/kit-gallery.sh` renders every preset on Mac, iPhone, iPad and TV
  into one page (`build/kit-gallery/index.html`).

## Navigation

- Pages open only through `navigate(Route)` onto the app's stack
  (`RoutedStack`). No `NavigationLink`, and no `NavigationStack` or
  `NavigationSplitView` in a screen (only a sheet's own root): a link to a
  view, or a stack inside the app's stack, does nothing on iOS.
- A page a Release build links to has its route outside `#if DEBUG`. An
  unknown Settings page falls through to Settings itself and looks like it
  worked. `scripts/kit-lint.py` checks both.
- Every link to a page is in a tap-through test (`iPhoneUITests/
  PhoneTapThroughTests.swift`): tap it, its own page opens (checked by
  something only that page has), Back returns.

## Done means checked where it runs

- A change is checked on each platform it touches, on the build people run:
  for iPhone/iPad UI, `CONFIG=Release scripts/test.sh phone` (Release, on the
  simulator). Working on the Mac, or in a Debug build, isn't evidence for the
  phone.
- A new test is shown to fail on the bug it's for (put the bug back, run it,
  see it fail) before it counts.

## Layout

- Pages read their width from `@Environment(\.pageWidth)` (set around every
  page by the shared navigation stack and each tab). Never measure a page
  from its own content or keep its width as state.
- Prefer the platform's own behaviour (focus scrolling, toolbars, sidebars)
  over custom machinery; custom scroll/focus code has repeatedly felt janky.

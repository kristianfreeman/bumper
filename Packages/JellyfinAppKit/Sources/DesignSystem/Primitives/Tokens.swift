public import SwiftUI

// The app's small vocabulary of spacing, corners, dimming and motion. A
// screen never picks a number for any of these: it names one of the steps
// here, so everything lines up on the same rhythm and moves the same way.
// `scripts/ui-lint.py` holds screens to it (rules space, radius, dim,
// motion, style).

/// Spacing steps: padding and the gaps in stacks. Each is a step on one
/// scale, the same on every device; sizes that grow with the screen (page
/// margins, gaps between sections and cards) live in the primitives'
/// metrics instead.
public enum Space {
    /// 2 — a hairline gap: a title and the line hugging it.
    public static let xxs: CGFloat = 2
    /// 4 — between lines of one block of text.
    public static let xs: CGFloat = 4
    /// 8 — between parts of one thing: an icon and its label.
    public static let s: CGFloat = 8
    /// 12 — inside a small control; between related things.
    public static let m: CGFloat = 12
    /// 16 — inside a panel; between items of a group.
    public static let l: CGFloat = 16
    /// 24 — between groups.
    public static let xl: CGFloat = 24
    /// 32 — around a panel's content on the TV; between blocks.
    public static let xxl: CGFloat = 32
    /// 48 — around a full-screen picture's controls.
    public static let xxxl: CGFloat = 48
    /// 64 — the widest: a full-screen overlay's margin on the TV.
    public static let huge: CGFloat = 64

    public static let steps: [CGFloat] = [xxs, xs, s, m, l, xl, xxl, xxxl, huge]
}

/// Corner radii: three, and the theme's own for cards.
public enum Radius {
    /// 6 — a chip, a badge, a small picture in a line.
    public static let small: CGFloat = 6
    /// 14 — a button, a tile, a control.
    public static let medium: CGFloat = 14
    /// 24 — a panel, a sheet, an overlay, a big cover.
    public static let large: CGFloat = 24
}

/// How much of a colour shows when it's secondary: text below text, a
/// control that's off, a picture behind words. Text colour itself comes from
/// the theme's roles (`primaryText`, `secondaryText`, `tertiaryText`).
public enum Dim {
    /// 0.9 — nearly full: a scrim at its darkest, a picture just held back.
    public static let strong = 0.9
    /// 0.75 — secondary: the line under a name, over a picture.
    public static let secondary = 0.75
    /// 0.5 — tertiary: a hint, a disabled control.
    public static let tertiary = 0.5
    /// 0.3 — a trace: a track behind a bar, a divider.
    public static let trace = 0.3
    /// 0.08 — a wash: a fill behind a control, a place for a picture.
    public static let wash = 0.08
    /// Not seen, but there to touch (a fully clear view takes no touches).
    public static let touchable = 0.001
    /// 0 to 1, by name: hidden or shown.
    public static func shown(_ on: Bool) -> Double { on ? 1 : 0 }
}

/// Motion: everything that moves moves one of these ways.
public enum Motion {
    /// Focus and press: a card lifting, a button lighting. Quick, no bounce.
    public static let focus: Animation = .smooth(duration: 0.22)
    /// Something changing on screen: a panel opening, a list filling, a
    /// control showing.
    public static let change: Animation = .smooth(duration: 0.32)
    /// One picture becoming another (an album's colours, a backdrop).
    public static let crossfade: Animation = .easeInOut(duration: 0.8)
    /// A value following time (a progress bar, a countdown): straight.
    public static func tracking(_ seconds: Double) -> Animation { .linear(duration: seconds) }
}

extension Theme {
    /// Text below secondary: a hint, a count, a chevron.
    public var tertiaryText: Color { secondaryText.opacity(Dim.secondary) }
}

extension Font {
    // Symbols at three sizes, following the text around them.

    /// A symbol beside a line of small text (a chevron, a status).
    public static var symbolSmall: Font { Layout.device == .mac ? .body : .callout }
    /// A symbol on a button or at a line's start.
    public static var symbol: Font { .title3 }
    /// A symbol that is the thing: an empty state, a tile's picture.
    public static var symbolLarge: Font { .largeTitle }
}

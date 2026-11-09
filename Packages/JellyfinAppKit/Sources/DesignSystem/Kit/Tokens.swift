public import SwiftUI

// The kit's tokens: every size, gap, corner, text style and colour strength a
// screen may use. Each has its own value per device (TV, Mac, iPad, iPhone),
// so a screen names a step, never a number, and never asks which device it's on.
//
//     .padding(Space.m)               not .padding(Platform.isTV ? 20 : 12)
//     .font(.rowTitle)                not .font(.headline)
//     .foregroundStyle(theme.tertiaryText)   not .opacity(0.5)
//
// A value a screen needs that isn't here becomes a token here (with its four
// values), not a number in the screen.

/// Gaps and padding, smallest to largest.
public enum Space {
    /// Between a line and the line under it.
    public static let xxs = Layout.pick(tv: 4, mac: 2, pad: 2, phone: 2)
    /// Inside small things: a badge, an icon and its label.
    public static let xs = Layout.pick(tv: 8, mac: 6, pad: 6, phone: 4)
    /// Between related things: a row's parts, buttons in a group.
    public static let s = Layout.pick(tv: 14, mac: 10, pad: 10, phone: 8)
    /// Inside a row or a card; between rows.
    public static let m = Layout.pick(tv: 22, mac: 14, pad: 14, phone: 12)
    /// Inside a panel; between groups on a page.
    public static let l = Layout.pick(tv: 32, mac: 20, pad: 20, phone: 16)
    /// Between a page's sections.
    public static let xl = Layout.pick(tv: 48, mac: 28, pad: 28, phone: 22)
    /// Around a page's main block (a hero, a player's panel).
    public static let xxl = Layout.pick(tv: 72, mac: 40, pad: 40, phone: 30)
    /// The biggest: a page's top before its title on the TV.
    public static let xxxl = Layout.pick(tv: 100, mac: 56, pad: 56, phone: 40)
}

/// Corner radii. Cards use the theme's (`theme.cardCornerRadius`).
public enum Radius {
    /// A badge, a thumbnail in a row.
    public static let xs = Layout.pick(tv: 6, mac: 4, pad: 4, phone: 4)
    /// A field, a small tile.
    public static let s = Layout.pick(tv: 12, mac: 8, pad: 8, phone: 8)
    /// A row, a card-like block.
    public static let m = Layout.pick(tv: 18, mac: 12, pad: 12, phone: 12)
    /// A panel.
    public static let l = Layout.pick(tv: 26, mac: 16, pad: 18, phone: 16)
    /// A big panel over video, a sheet.
    public static let xl = Layout.pick(tv: 36, mac: 22, pad: 24, phone: 22)
}

/// Fixed sizes of things (not gaps).
public enum Size {
    /// The smallest a tappable thing may be.
    public static let hitTarget = Layout.pick(tv: 66, mac: 28, pad: 44, phone: 44)
    /// SF Symbols: small (in a row), medium (a control), large (a lone action), hero (an empty state).
    public static let iconS = Layout.pick(tv: 26, mac: 13, pad: 16, phone: 16)
    public static let iconM = Layout.pick(tv: 36, mac: 18, pad: 22, phone: 22)
    public static let iconL = Layout.pick(tv: 56, mac: 28, pad: 34, phone: 32)
    public static let iconHero = Layout.pick(tv: 96, mac: 48, pad: 56, phone: 52)
    /// A row's picture (a song's cover, a server's symbol).
    public static let thumb = Layout.pick(tv: 64, mac: 36, pad: 40, phone: 40)
    /// A row's leading column for a number or a symbol.
    public static let lead = Layout.pick(tv: 44, mac: 24, pad: 28, phone: 28)
    /// A bigger round picture: a profile, a server.
    public static let avatar = Layout.pick(tv: 120, mac: 56, pad: 64, phone: 56)
    /// The widest running text should get.
    public static let readable = Layout.pick(tv: 1000, mac: 640, pad: 640, phone: 10_000)
    /// A panel beside or over the content (Up Next, a player's options).
    public static let panel = Layout.pick(tv: 760, mac: 380, pad: 400, phone: 10_000)
    /// A form's column (sign-in, a server's address).
    public static let form = Layout.pick(tv: 900, mac: 460, pad: 520, phone: 10_000)
    /// A bar's thickness (progress, a scrubber).
    public static let bar = Layout.pick(tv: 8, mac: 4, pad: 5, phone: 5)
}

extension Font {
    /// A page's title ("Movies", "Settings").
    public static var pageTitle: Font { .system(size: Layout.pageTitle, weight: .bold) }
    /// A smaller page's title (an album, a collection).
    public static var pageTitleSmall: Font { .system(size: Layout.pageTitleSmall, weight: .bold) }
    /// The biggest words on a hero (a film's name over its art).
    public static var heroTitle: Font { .system(size: Layout.pick(tv: 76, mac: 44, pad: 48, phone: 32), weight: .bold) }
    /// Big emphasised words that aren't a page title (an empty state, a player's title).
    public static var displayText: Font {
        Layout.device == .mac ? .system(size: 26, weight: .bold) : .title.weight(.bold)
    }
    /// A heading inside a page or a panel ("Up Next", "Audio").
    public static var headingText: Font {
        Layout.device == .mac ? .system(size: 17, weight: .semibold) : .title3.weight(.semibold)
    }
    /// A row's or a tile's name.
    public static var rowTitle: Font { Layout.device == .mac ? .body.weight(.semibold) : .headline }
    /// Text to read at body size.
    public static var bodyText: Font { .body }
    /// An SF Symbol at a kit size.
    public static func symbol(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight) }
}

extension Theme {
    /// The quietest text: a hint, a time that matters least.
    public var tertiaryText: Color { secondaryText.opacity(0.7) }
    /// A faint fill: a control at rest, a placeholder.
    public var fill: Color { primaryText.opacity(0.08) }
    /// A stronger fill: a selected row, a control pressed.
    public var fillStrong: Color { primaryText.opacity(0.16) }
    /// A hairline: a divider, an outline.
    public var line: Color { primaryText.opacity(0.14) }
    /// Behind words over a picture.
    public var scrim: Color { Color.black.opacity(0.55) }
    /// Text on the accent colour.
    public var onAccent: Color { colorScheme == .light ? .white : .black }
    /// A warning (a schedule that runs over, an error).
    public var warning: Color { Color(red: 1, green: 0.42, blue: 0.38) }
}

/// Colours over playing video and full-screen art (the player, Now Playing):
/// always light on dark, whatever the theme.
public enum VideoInk {
    public static let primary = Color.white
    public static let secondary = Color.white.opacity(0.72)
    public static let tertiary = Color.white.opacity(0.5)
    public static let fill = Color.white.opacity(0.12)
    public static let fillStrong = Color.white.opacity(0.22)
    public static let line = Color.white.opacity(0.2)
    public static let scrim = Color.black.opacity(0.6)
    /// The darkest backdrop (behind a cover, letterboxing).
    public static let backdrop = Color.black
}

/// A focused thing on the TV (and the kit's Focused state): white, dark words.
public enum FocusInk {
    public static let background = Color.white
    public static let foreground = Color.black
    public static let secondary = Color.black.opacity(0.6)
    public static let fill = Color.black.opacity(0.08)
}

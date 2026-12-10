public import SwiftUI

// Over the picture: the video player's controls, its panels, its notices.
// White type on the dark of a scrim or a panel (`overVideoPanel`), sized to
// read from the sofa on the TV and as the system's own controls do in a
// hand. The type and the sizes are here, once, per device.

extension Font {
    /// A row's or tab's name in a player panel ("English", "Info").
    public static var overlayTitle: Font { .system(size: Layout.pick(tv: 34, mac: 15, pad: 16, phone: 15)) }
    /// The line under it.
    public static var overlayDetail: Font { .system(size: Layout.pick(tv: 24, mac: 12, pad: 13, phone: 12)) }
    /// Text set small over the picture: what's playing, its description.
    public static var overlaySmall: Font { .system(size: Layout.pick(tv: 27, mac: 13, pad: 13, phone: 13)) }
    /// A value at a row's end ("1.5×", "12 min").
    public static var overlayValue: Font { .system(size: Layout.pick(tv: 28, mac: 13, pad: 14, phone: 13), weight: .semibold).monospacedDigit() }
    /// The times under the timeline.
    public static var overlayClock: Font { .system(size: Layout.pick(tv: 30, mac: 15, pad: 15, phone: 13), weight: .medium).monospacedDigit() }
    /// A hint over the picture ("Info ⌄").
    public static var overlayHint: Font { .system(size: Layout.pick(tv: 30, mac: 15, pad: 15, phone: 13)) }
    /// The chevron beside a hint.
    public static var overlayHintSymbol: Font { .system(size: Layout.pick(tv: 22, mac: 11, pad: 11, phone: 10), weight: .bold) }
    /// A symbol at a row's start (a check, a speaker).
    public static var overlaySymbol: Font { .system(size: Layout.pick(tv: 28, mac: 14, pad: 14, phone: 14), weight: .bold) }
    /// A symbol that stands for a row (the iPhone beside "Control this…").
    public static var overlaySymbolLarge: Font { .system(size: Layout.pick(tv: 40, mac: 20, pad: 22, phone: 20)) }
    /// A skip's badge: its symbol (bigger in the middle) and its count.
    public static func flashSymbol(center: Bool) -> Font {
        .system(size: center ? OverlayMetrics.flashCenterSymbol : OverlayMetrics.flashSymbol, weight: .semibold)
    }
    public static var flashCount: Font { .system(size: Layout.pick(tv: 28, mac: 17, pad: 17, phone: 17), weight: .semibold).monospacedDigit() }
}

/// The player's sizes over the picture, per device.
public enum OverlayMetrics {
    // A skip's badge.
    public static let flashInset = Layout.pick(tv: 220, mac: 48, pad: 48, phone: 48)
    public static let flashDisc = Layout.pick(tv: 150, mac: 90, pad: 90, phone: 90)
    public static let flashSymbol = Layout.pick(tv: 48, mac: 29, pad: 29, phone: 29)
    public static let flashCenterSymbol = Layout.pick(tv: 64, mac: 38, pad: 38, phone: 38)
    public static let flashGap = Layout.pick(tv: 12, mac: 8, pad: 8, phone: 8)

    // A notice at the top ("Simpler subtitles").
    public static let noticeTop = Layout.pick(tv: 70, mac: 24, pad: 24, phone: 24)
    public static let noticeInset = EdgeInsets(top: Layout.pick(tv: 14, mac: 8, pad: 8, phone: 8), leading: Layout.pick(tv: 28, mac: 16, pad: 16, phone: 16),
                                               bottom: Layout.pick(tv: 14, mac: 8, pad: 8, phone: 8), trailing: Layout.pick(tv: 28, mac: 16, pad: 16, phone: 16))
    public static let noticeRadius = Layout.pick(tv: Radius.large, mac: Radius.medium, pad: Radius.medium, phone: Radius.medium)

    // The TV's panels below the picture (Info, Up Next, Playback).
    /// A column of options.
    public static let column = Layout.pick(tv: 620, mac: 360, pad: 360, phone: 320)
    /// A tile of what's next.
    public static let tile = Layout.pick(tv: 400, mac: 240, pad: 240, phone: 200)
    /// The symbol column at a row's start.
    public static let rowSymbol = Layout.pick(tv: 30, mac: 18, pad: 18, phone: 18)
    /// A round control at a row's start (the speaker picker).
    public static let rowControl = Layout.pick(tv: 66, mac: 36, pad: 36, phone: 36)
    /// How far the scrim rises above the panel.
    public static let scrimRise = Layout.pick(tv: 90, mac: 48, pad: 48, phone: 40)

    // About what's playing.
    /// Its picture, and the next one's.
    public static let aboutArt = Layout.pick(tv: 300, mac: 120, pad: 120, phone: 120)
    public static let nextArt = Layout.pick(tv: 300, mac: 160, pad: 160, phone: 200)
    /// Between the picture and the words, and the words and the side.
    public static let aboutGap = Layout.pick(tv: 28, mac: 14, pad: 14, phone: 14)
    public static let sideGap = Layout.pick(tv: 32, mac: 18, pad: 18, phone: 16)
    /// The side column (who's in it, the sleep timer).
    public static let side = Layout.pick(tv: 400, mac: 240, pad: 240, phone: 240)
    /// From the divider to the side column (under the words on a phone).
    public static let sideInset = Layout.pick(tv: 28, mac: 14, pad: 14, phone: 0)
    /// Between lines of words.
    public static let lineGap = Layout.pick(tv: 4, mac: 2, pad: 2, phone: 2)
    /// Inside the next one's picture, around its name.
    public static let artInset = Layout.pick(tv: 14, mac: 8, pad: 8, phone: 8)
    public static let artRadius = Layout.pick(tv: Radius.medium, mac: Radius.small, pad: Radius.small, phone: Radius.small)
    /// Lines of a description.
    public static let proseLines = Layout.device == .tv ? 5 : 4
}

/// The end of a film or episode: a few choices of what now, over the last
/// frame or the credits. Its sizes, per device.
public enum EndCardMetrics {
    /// Between the heading and the choices.
    public static let gap = Layout.pick(tv: 44, mac: 22, pad: 22, phone: 22)
    public static let headingGap = Layout.pick(tv: 8, mac: 4, pad: 4, phone: 4)
    public static let choiceGap = Layout.pick(tv: 32, mac: 14, pad: 14, phone: 12)
    /// The choices are no wider than this together.
    public static let width = Layout.pick(tv: 1720, mac: 1100, pad: 1100, phone: .infinity)
    public static let margin = Layout.pick(tv: 40, mac: 40, pad: 40, phone: 16)
    /// A choice: its picture's width, inside it, between its lines, its corners.
    public static let art = Layout.pick(tv: 380, mac: 240, pad: 240, phone: 112)
    public static let inset = Layout.pick(tv: 18, mac: 10, pad: 10, phone: 10)
    public static let stackGap = Layout.pick(tv: 16, mac: 10, pad: 10, phone: 12)
    public static let lineGap = Layout.pick(tv: 4, mac: 2, pad: 2, phone: 2)
    public static let radius = Layout.pick(tv: Radius.large, mac: Radius.medium, pad: Radius.medium, phone: Radius.medium)
    public static let artRadius = Layout.pick(tv: Radius.medium, mac: Radius.small, pad: Radius.small, phone: Radius.small)
    /// Lines of a choice's description.
    public static let proseLines = Layout.device == .phone ? 2 : 3
}

extension Font {
    /// A choice's symbol where it has no picture ("Done for tonight").
    public static var endCardSymbol: Font { .system(size: Layout.pick(tv: 64, mac: 34, pad: 34, phone: 22), weight: .light) }
}

/// The player's touch controls (iPhone, iPad, Mac): sizes, per device.
public enum TouchMetrics {
    /// From the screen's edge to the controls.
    public static let margin = Layout.pick(tv: 28, mac: 28, pad: 28, phone: 16)
    /// The transport's skip symbols (Play's is half again as big), and the
    /// gap between them; `short`: a phone held sideways, little height.
    public static func transportSymbol(short: Bool) -> CGFloat { short ? 22 : Layout.pick(tv: 30, mac: 30, pad: 30, phone: 26) }
    public static func transportGap(short: Bool) -> CGFloat { short ? 56 : Layout.pick(tv: 64, mac: 64, pad: 64, phone: 40) }
    /// Under the timeline.
    public static func bottom(short: Bool) -> CGFloat { short ? 6 : Layout.pick(tv: 20, mac: 20, pad: 20, phone: 4) }
    /// The title and timeline at the bottom when the controls are up.
    public static let controlsHeight = Layout.pick(tv: 190, mac: 190, pad: 190, phone: 150)
    /// The Skip Intro button: in from the side, and up from the bottom.
    public static let skipInset = Layout.pick(tv: 90, mac: Layout.horizontalMargin + 8, pad: Layout.horizontalMargin + 8, phone: Layout.horizontalMargin + 8)
    public static let skipRaised = Layout.pick(tv: 300, mac: 190, pad: 190, phone: 150)
    public static let skipRest = Layout.pick(tv: 90, mac: 16, pad: 16, phone: 16)
    /// A sheet's least size on the Mac (Up Next, the options): nil elsewhere.
    public static let sheetMinWidth: CGFloat? = Layout.device == .mac ? 460 : nil
    public static let sheetMinHeight: CGFloat? = Layout.device == .mac ? 520 : nil
}

extension Font {
    /// What's playing, at the top of the touch controls.
    public static var playerTitle: Font { Layout.device == .phone ? .headline : .title3.weight(.semibold) }
    /// A symbol on a round glass button, at the button's size.
    public static func glassSymbol(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
}

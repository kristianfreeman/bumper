public import JellyfinAPI
public import SwiftUI

// Now Playing — music and audiobooks — is a full-screen picture: the cover,
// big, over a wash of itself; what's playing; how far in; the transport. The
// pieces and their sizes are here, once, so both read as the same screen.

/// The cover on Now Playing: big, rounded, lifted off the wash behind it,
/// a little smaller while paused.
public struct NowPlayingCover: View {
    let item: BaseItem?
    let size: CGFloat
    let playing: Bool

    public init(_ item: BaseItem?, size: CGFloat, playing: Bool) {
        self.item = item
        self.size = size
        self.playing = playing
    }

    public var body: some View {
        Group {
            if let item { Artwork(item: item, kind: .poster, width: size) } else { PictureWell() }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: NowPlayingMetrics.coverRadius))
        .shadow(color: .black.opacity(Dim.tertiary), radius: size / 15, y: size / 30)
        .scaleEffect(playing ? 1 : 0.92)
        .animation(Motion.change, value: playing)
    }
}

/// What's playing: its name, then who it's by, then where it's from — each
/// on its own line, so a long album never cuts the artist off.
public struct NowPlayingTitles: View {
    let title: String
    let byline: String?
    let source: String?
    let alignment: HorizontalAlignment
    let identifier: String?

    /// `identifier`: the name's, for tests.
    public init(_ title: String, byline: String? = nil, source: String? = nil, alignment: HorizontalAlignment = .leading, identifier: String? = nil) {
        self.title = title
        self.identifier = identifier
        self.byline = byline
        self.source = source
        self.alignment = alignment
    }

    public var body: some View {
        VStack(alignment: alignment, spacing: NowPlayingMetrics.titleGap) {
            Text(title).font(.nowPlayingTitle).foregroundStyle(.white)
                .lineLimit(Truncation.name).minimumScaleFactor(0.8)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
                .accessibilityIdentifier(identifier ?? "")
            if let byline {
                Text(byline).font(.nowPlayingByline).foregroundStyle(.white.opacity(Dim.secondary)).lineLimit(Truncation.line)
            }
            if let source {
                Text(source).font(.lineSubtitle).foregroundStyle(.white.opacity(Dim.secondary)).lineLimit(Truncation.line)
            }
        }
    }
}

/// How far in: a bar, filled to `fraction`.
public struct ProgressTrack: View {
    let fraction: Double

    public init(_ fraction: Double) { self.fraction = fraction }

    public var body: some View {
        Capsule().fill(.white.opacity(Dim.trace))
            .overlay(alignment: .leading) {
                Capsule().fill(.white)
                    .containerRelativeFrame(.horizontal) { width, _ in max(NowPlayingMetrics.track, width * min(1, max(0, fraction))) }
            }
            .frame(height: NowPlayingMetrics.track)
            .clipShape(.capsule)
            .accessibilityElement()
            .accessibilityValue(Text(fraction.formatted(.percent.precision(.fractionLength(0)))))
    }
}

/// A round transport button — previous, play or pause, next — all the same
/// size: which one is focused is what's bigger, never the one in the middle.
public struct TransportButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    public init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(DiscStyle())
        .accessibilityLabel(title)
    }

    private struct DiscStyle: ButtonStyle {
        @Environment(\.isFocused) private var focused

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.transportSymbol)
                .foregroundStyle(focused ? Color.black : Color.white)
                .frame(width: NowPlayingMetrics.disc, height: NowPlayingMetrics.disc)
                .background(Circle().fill(focused ? Color.white : Color.white.opacity(Dim.wash)))
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : focused ? Layout.cardLift : 1)
                .animation(Motion.focus, value: focused)
                .animation(Motion.focus, value: configuration.isPressed)
        }
    }
}

extension Font {
    /// What's playing, on Now Playing.
    public static var nowPlayingTitle: Font { .system(size: Layout.pick(tv: 48, mac: 24, pad: 24, phone: 22), weight: .bold) }
    /// Who it's by, on Now Playing.
    public static var nowPlayingByline: Font { .system(size: Layout.pick(tv: 38, mac: 17, pad: 17, phone: 17), weight: .medium) }
    /// A transport button's symbol.
    public static var transportSymbol: Font { .system(size: NowPlayingMetrics.disc * 0.36, weight: .semibold) }
}

/// Now Playing's sizes, per device.
public enum NowPlayingMetrics {
    /// Between the cover and what's beside it.
    public static let coverGap = Layout.pick(tv: 90, mac: 48, pad: 48, phone: 32)
    /// Between the titles, the progress, the transport and the options.
    public static let blockGap = Layout.pick(tv: 40, mac: 24, pad: 24, phone: 20)
    /// The column beside the cover is no wider than this.
    public static let column = Layout.pick(tv: 900, mac: 560, pad: 560, phone: .infinity)
    /// Around it all.
    public static let margin = Layout.pick(tv: 100, mac: 48, pad: 48, phone: 24)
    /// The cover's corners.
    public static let coverRadius = Layout.pick(tv: Radius.large, mac: Radius.medium, pad: Radius.medium, phone: Radius.medium)
    /// Between a name and the lines under it.
    public static let titleGap = Layout.pick(tv: 8, mac: 4, pad: 4, phone: 4)
    /// A transport button.
    public static let disc = Layout.pick(tv: 96, mac: 64, pad: 64, phone: 64)
    /// Between transport buttons.
    public static let transportGap = Layout.pick(tv: 30, mac: 28, pad: 28, phone: 28)
    /// Between option pills (shuffle, repeat, speed…).
    public static let optionGap = Layout.pick(tv: 22, mac: 18, pad: 18, phone: 18)
    /// The progress bar's thickness.
    public static let track = Layout.pick(tv: 10, mac: 6, pad: 6, phone: 6)
    /// A side panel (Up Next, Chapters): its width, its margin from the
    /// screen's edge, and inside it.
    public static let panelWidth = Layout.pick(tv: 760, mac: 380, pad: 380, phone: 360)
    public static let panelMargin = Layout.pick(tv: 60, mac: 20, pad: 20, phone: 16)
    public static let panelPadding = Layout.pick(tv: 30, mac: 16, pad: 16, phone: 16)
    /// A panel's heading, in line with its lines.
    public static let panelInset = Layout.pick(tv: 20, mac: 4, pad: 4, phone: 4)
    /// A book's cover (the TV's Now Playing for books).
    public static let bookCover = Layout.pick(tv: 600, mac: 360, pad: 360, phone: 280)
    /// A list of chapters beside the cover, scrolling.
    public static let chaptersHeight = Layout.pick(tv: 800, mac: 420, pad: 420, phone: 420)
    /// A touch screen's handle at the top, to pull Now Playing away, and the
    /// band it sits in.
    public static let grabber = CGSize(width: 36, height: 5)
    public static let grabberRoom: CGFloat = 32
}

/// The mini player's sizes (the bar above the tabs while music plays).
public enum MiniPlayerMetrics {
    public static let verticalInset = Layout.pick(tv: 0, mac: 8, pad: 0, phone: 0)
}

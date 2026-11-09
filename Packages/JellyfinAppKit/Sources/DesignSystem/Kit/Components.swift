public import JellyfinAPI
public import SwiftUI

// The kit's shared pieces: what screens used to build for themselves (a
// song row, a chapter row, a settings row, a panel over the video, a page's
// title). Each has a story in KitStories.swift.

// MARK: - Buttons

/// No system look: the label draws its own (a row, a tile, a face).
/// Pressed, it dims a little.
public struct BareButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

// MARK: - Rows

/// What sits at the start of a row.
public enum RowLead {
    /// A track or chapter number ("–" when unknown).
    case number(Int?)
    /// What's playing now: the speaker.
    case playing
    /// An SF Symbol.
    case symbol(String)
    /// A picture: a song's cover, a show's still.
    case artwork(BaseItem, ArtworkKind)
    case none
}

/// One line of a list: something at the start, a title and a line under it,
/// something at the end. Focused (the TV) it turns white with dark words.
///
///     Button { play(song) } label: {
///         KitRow(song.name, subtitle: song.artistLine, lead: .number(song.indexNumber), current: isPlaying) {
///             Text(song.runtimeText)
///         }
///     }
///     .buttonStyle(BareButtonStyle())
public struct KitRow<Trailing: View>: View {
    public enum Style: Sendable {
        /// Plain, on the page (a song list, chapters): a fill only when focused.
        case plain
        /// On a surface of its own (a download, a queue entry, a setting).
        case card
        /// Over video (the player's options, Up Next).
        case overVideo
    }

    let title: String
    let subtitle: String?
    let lead: RowLead
    let current: Bool
    let style: Style
    let trailing: Trailing
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused
    @Environment(\.theme) private var theme

    public init(_ title: String, subtitle: String? = nil, lead: RowLead = .none, current: Bool = false, style: Style = .plain,
                @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.lead = lead
        self.current = current
        self.style = style
        self.trailing = trailing()
    }

    private var focused: Bool { systemFocused || kitFocused }
    private var ink: Color { focused ? FocusInk.foreground : style == .overVideo ? VideoInk.primary : theme.primaryText }
    private var quiet: Color { focused ? FocusInk.secondary : style == .overVideo ? VideoInk.secondary : theme.secondaryText }

    public var body: some View {
        HStack(spacing: Space.m) {
            leadView
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title).font(.rowTitle.weight(current ? .semibold : .regular)).foregroundStyle(ink).lineLimit(1)
                if let subtitle { Text(subtitle).font(.smallText).foregroundStyle(quiet).lineLimit(1) }
            }
            Spacer(minLength: Space.s)
            trailing.font(.smallText.monospacedDigit()).foregroundStyle(quiet)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, style == .plain ? Space.s : Space.m)
        .frame(minHeight: Size.hitTarget)
        .background(background, in: .rect(cornerRadius: Radius.m))
        .contentShape(.rect)
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private var background: Color {
        if focused { return FocusInk.background }
        switch style {
        case .plain: return current ? theme.fill : .clear
        case .card: return current ? theme.fillStrong : theme.fill
        case .overVideo: return current ? VideoInk.fillStrong : VideoInk.fill
        }
    }

    @ViewBuilder private var leadView: some View {
        switch lead {
        case .number(let n):
            Text(n.map(String.init) ?? "–").font(.smallText.monospacedDigit()).foregroundStyle(quiet).frame(width: Size.lead)
        case .playing:
            Image(systemName: "speaker.wave.2.fill").font(.symbol(Size.iconS)).foregroundStyle(focused ? FocusInk.foreground : theme.accent)
                .frame(width: Size.lead)
        case .symbol(let name):
            Image(systemName: name).font(.symbol(Size.iconS)).foregroundStyle(ink).frame(width: Size.lead)
        case .artwork(let item, let kind):
            Artwork(item: item, kind: kind, width: Size.thumb)
                .frame(width: Size.thumb, height: kind == .poster ? Size.thumb : Size.thumb * 9 / 16)
                .clipShape(.rect(cornerRadius: Radius.xs))
        case .none:
            EmptyView()
        }
    }
}

extension KitRow where Trailing == EmptyView {
    public init(_ title: String, subtitle: String? = nil, lead: RowLead = .none, current: Bool = false, style: Style = .plain) {
        self.init(title, subtitle: subtitle, lead: lead, current: current, style: style) { EmptyView() }
    }
}

// MARK: - Headers

/// A row's title, and its line of copy when it has one: the one header for
/// every row on Home and in the libraries. The gap to the cards is the same
/// with a line or without, and on the TV it's wide enough for a focused
/// card's lift, so the card never crowds the title.
public struct RowHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// The row's name for tests ("collection.resume"): on the words only,
    /// so the controls beside them keep their own.
    var identifier: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.theme) private var theme

    /// From the header's last line to the top of the cards.
    public static var gap: CGFloat { Layout.pick(tv: 40, mac: 14, pad: 14, phone: 14) }

    public init(_ title: String, subtitle: String? = nil, identifier: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.identifier = identifier
        self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .center, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.sectionTitle).foregroundStyle(theme.primaryText)
                if let subtitle {
                    Text(subtitle).font(.sectionSubtitle).foregroundStyle(theme.secondaryText).lineLimit(2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(identifier ?? "")
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.bottom, Self.gap)
    }
}

extension RowHeader where Trailing == EmptyView {
    public init(_ title: String, subtitle: String? = nil, identifier: String? = nil) {
        self.init(title, subtitle: subtitle, identifier: identifier) { EmptyView() }
    }
}

/// A page's title and the line under it ("Movies" / "600 films, 480 you haven't seen.").
public struct PageHeader: View {
    public enum Scale: Sendable { case regular, small }
    let title: String
    let lede: String?
    let size: Scale
    @Environment(\.theme) private var theme

    public init(_ title: String, lede: String? = nil, size: Scale = .regular) {
        self.title = title
        self.lede = lede
        self.size = size
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(size == .regular ? .pageTitle : .pageTitleSmall).foregroundStyle(theme.primaryText)
                .lineLimit(3).accessibilityAddTraits(.isHeader)
            if let lede {
                Text(lede).font(.pageLede).foregroundStyle(theme.secondaryText).frame(maxWidth: Size.readable, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Surfaces

extension View {
    /// A block on a surface of its own: a download, a queue entry, a sign-in card.
    public func kitSurface(padding: CGFloat = Space.m, cornerRadius: CGFloat = Radius.l) -> some View {
        modifier(KitSurface(padding: padding, cornerRadius: cornerRadius))
    }
}

private struct KitSurface: ViewModifier {
    let padding: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.padding(padding).background(theme.surface, in: .rect(cornerRadius: cornerRadius))
    }
}

/// A panel: over video (glass, or a dark fill on older TVs) or on the page.
/// A title when it has one; its content below.
/// Where a panel sits.
public enum PanelStyle: Sendable { case overVideo, page }

public struct Panel<Content: View>: View {
    public typealias Style = PanelStyle
    let title: String?
    let style: Style
    let content: Content
    @Environment(\.theme) private var theme

    public init(_ title: String? = nil, style: Style = .overVideo, @ViewBuilder content: () -> Content) {
        self.title = title
        self.style = style
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let title {
                Text(title).font(.headingText).foregroundStyle(style == .overVideo ? VideoInk.primary : theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(Space.l)
        .modifier(PanelBackground(style: style))
    }
}

private struct PanelBackground: ViewModifier {
    let style: PanelStyle
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        switch style {
        case .overVideo: content.overVideoPanel(cornerRadius: Radius.xl)
        case .page: content.background(theme.surface, in: .rect(cornerRadius: Radius.l))
        }
    }
}

// MARK: - Small pieces

/// An SF Symbol in a circle: a server, an empty state, an account action.
public struct SymbolDisc: View {
    let symbol: String
    let size: CGFloat
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused
    @Environment(\.theme) private var theme

    public init(_ symbol: String, size: CGFloat = Size.thumb) {
        self.symbol = symbol
        self.size = size
    }

    public var body: some View {
        let focused = systemFocused || kitFocused
        Image(systemName: symbol)
            .font(.symbol(size * 0.42))
            .frame(width: size, height: size)
            .foregroundStyle(focused ? FocusInk.foreground : theme.primaryText)
            .background(focused ? FocusInk.fill : theme.fill, in: .circle)
    }
}

/// "Now Playing: The Old Pier" — back to what's playing while browsing
/// (music, an audiobook).
public struct NowPlayingChip: View {
    let title: String
    let isPlaying: Bool
    let action: () -> Void

    public init(_ title: String, isPlaying: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isPlaying = isPlaying
        self.action = action
    }

    public var body: some View {
        Pill(title, alwaysShowsTitle: true, icon: {
            Image(systemName: isPlaying ? "waveform" : "pause.fill")
                .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                .font(.symbol(Size.iconS))
        }, action: action)
        .accessibilityIdentifier("nowPlaying")
    }
}

/// Lays children out left to right, wrapping onto new lines.
public struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat

    public init(spacing: CGFloat) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            line = max(line, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + line)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}

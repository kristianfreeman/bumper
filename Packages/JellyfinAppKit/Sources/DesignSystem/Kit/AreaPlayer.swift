public import AVKit
import Instrumentation
public import JellyfinAPI
public import SwiftUI

// The kit's pieces for what's drawn over playing video (the player, and
// anything else full screen over a picture): its extra tokens, the touch
// player's glass buttons, the timeline, the TV's hints, tabs and tiles, and
// the end card's choices. Stories: `KitStory.playerStories`, below.

// MARK: - Tokens

extension VideoInk {
    /// Over the picture with what's under it still showing: the end card
    /// over rolling credits, the middle of a band rising from the foot.
    public static let dim = Color.black.opacity(0.75)
    /// Nearly opaque: the foot of the controls' scrim, under a card's words
    /// on its art, the end card over the last frame.
    public static let shade = Color.black.opacity(0.9)
    /// A drop shadow under words and pictures over the video, so they read
    /// on a bright frame.
    public static let shadow = Color.black.opacity(0.5)
}

extension Size {
    /// A column in a panel over the video (Subtitles beside Audio, the two
    /// sides of Playback).
    public static let panelColumn = Layout.pick(tv: 620, mac: 340, pad: 360, phone: 10_000)
    /// The tallest a list in a panel over the video gets before it scrolls.
    public static let panelList = Layout.pick(tv: 560, mac: 360, pad: 420, phone: 420)
    /// A tab's content in a panel over the video: one height for every tab,
    /// so moving along the tabs never moves the panel.
    public static let tabContent = Layout.pick(tv: 300, mac: 200, pad: 220, phone: 220)
    /// What words and buttons on the picture keep clear of while the
    /// controls are up: the timeline and the row under it.
    public static let videoControls = Layout.pick(tv: 300, mac: 190, pad: 190, phone: 150)
    /// The timeline alone along the foot of a picture (a split's band).
    public static let videoTimeline = Layout.pick(tv: 120, mac: 64, pad: 64, phone: 64)
    /// A picture of something beside its words: an episode's still by its
    /// overview, a row's picture in Up Next.
    public static let still = Layout.pick(tv: 300, mac: 120, pad: 120, phone: 112)
    /// A hairline's thickness: a divider between two parts of a panel.
    public static let hairline = Layout.pick(tv: 1, mac: 1, pad: 1, phone: 1)
}

// MARK: - Behaviour

extension View {
    /// A sheet's title small, in its bar (iPhone, iPad); the Mac's and the
    /// TV's bars have their own.
    @ViewBuilder public func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// A sheet at a size to use on the Mac (a window's sheet otherwise opens
    /// at its content's smallest); the system sizes it elsewhere.
    @ViewBuilder public func macSheetSize() -> some View {
        #if os(macOS)
        frame(minWidth: Size.form, minHeight: 520)
        #else
        self
        #endif
    }
}

// MARK: - Glass buttons

/// How big a glass disc is, by what it's for.
public enum GlassDiscSize: Sendable {
    /// A control in a row (Audio & Subtitles, More, Picture in Picture).
    case small
    /// Close, at the top.
    case regular
    /// Back and forward 10 s.
    case skip
    /// Play and pause, between the skips.
    case play

    /// The symbol's size; `compact` where there's little height (a phone on
    /// its side, a split's band of picture).
    func symbol(compact: Bool) -> CGFloat {
        let skip = compact ? 22 : Layout.pick(tv: 30, mac: 30, pad: 30, phone: 26)
        return switch self {
        case .small: 15
        case .regular: 17
        case .skip: skip
        case .play: skip * 1.45
        }
    }
}

/// An SF Symbol (or a system control) in a glass circle over the picture,
/// big enough to hit: the touch player's buttons. Put it in a `Button` with
/// `BareButtonStyle`, or use it as a `Menu`'s label. A state that's on shows
/// as the filled glyph, not a lit button.
///
///     Button { close() } label: { GlassDisc("xmark", size: .regular) }
///         .buttonStyle(BareButtonStyle())
public struct GlassDisc<Content: View>: View {
    let size: GlassDiscSize
    let compact: Bool
    let content: Content

    public init(size: GlassDiscSize = .small, compact: Bool = false, @ViewBuilder content: () -> Content) {
        self.size = size
        self.compact = compact
        self.content = content()
    }

    public var body: some View {
        let symbol = size.symbol(compact: compact)
        let diameter = max(40, symbol * 2.4)
        content
            .font(.symbol(symbol))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(VideoInk.primary)
            .frame(width: diameter, height: diameter)
            .glassEffect(.regular.interactive(), in: .circle)
            .contentShape(.circle)
    }
}

extension GlassDisc where Content == Image {
    public init(_ symbol: String, size: GlassDiscSize = .small, compact: Bool = false) {
        self.init(size: size, compact: compact) { Image(systemName: symbol) }
    }
}

/// The system's own speaker picker — AirPlay speakers, a HomePod, the TV —
/// which tvOS otherwise keeps behind Control Center. The real
/// AVRoutePickerView: the system draws it, focuses it and presents its
/// picker. (Pressing a hidden one for a button of ours didn't present
/// anything on tvOS.)
#if canImport(UIKit)
public struct SpeakerPickerButton: UIViewRepresentable {
    var size: CGFloat

    public init(size: CGFloat) { self.size = size }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.prioritizesVideoDevices = false             // speakers first, not AirPlay video
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "control.speakers"
        view.accessibilityLabel = "Speakers"
        return view
    }

    public func updateUIView(_ view: AVRoutePickerView, context: Context) {}

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: AVRoutePickerView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    /// Only writes the trace: AVKit calls these off the main thread (the
    /// picker's closing came on an XPC queue, and a main-actor method trapped).
    public final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        nonisolated public func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            TraceFile.write("player", "speakers: the picker opened")
        }
        nonisolated public func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            TraceFile.write("player", "speakers: the picker closed")
        }
    }
}
#else
public struct SpeakerPickerButton: NSViewRepresentable {
    var size: CGFloat

    public init(size: CGFloat) { self.size = size }

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.setAccessibilityIdentifier("control.speakers")
        view.setAccessibilityLabel("Speakers")
        return view
    }

    public func updateNSView(_ view: AVRoutePickerView, context: Context) {}

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVRoutePickerView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}
#endif

/// A short state in a filled capsule over the picture ("Untracked").
public struct StatusTag: View {
    let title: String
    let systemImage: String

    public init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        Label(title, systemImage: systemImage)
            .font(.labelText.weight(.semibold))
            .foregroundStyle(FocusInk.foreground)
            .padding(.horizontal, Space.s)
            .padding(.vertical, Space.xs)
            .background(FocusInk.background, in: .capsule)
    }
}

// MARK: - Over the picture

/// A press confirmed over the picture: pause, play, ±10 s.
public struct PressFlash: Equatable, Sendable {
    public enum Edge: Sendable { case leading, center, trailing }
    public let id = UUID()
    public let symbol: String
    public let edge: Edge
    /// Presses in a row on the same side ("−30 s" after three).
    public var count: Int

    public init(symbol: String, edge: Edge, count: Int = 1) {
        self.symbol = symbol
        self.edge = edge
        self.count = count
    }
}

/// One badge per side, fixed in place: it fades in and out, and another
/// press on the same side bounces it (and counts up) instead of replacing
/// it. (One badge moved between sides slid across the screen, and each press
/// scaled a new one in over the old.)
public struct FlashOverlay: View {
    let flash: PressFlash?
    private let scale = Layout.pick(tv: 1, mac: 0.6, pad: 0.6, phone: 0.6)

    public init(flash: PressFlash?) { self.flash = flash }

    public var body: some View {
        ZStack {
            ForEach([PressFlash.Edge.leading, .center, .trailing], id: \.self) { edge in
                Group {
                    if let flash, flash.edge == edge {
                        badge(flash).transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, alignment: alignment(edge))
            }
        }
        .padding(.horizontal, Layout.pick(tv: 220, mac: 48, pad: 48, phone: 48))
        .frame(maxHeight: .infinity)
        .animation(.spring(duration: 0.25), value: flash?.edge)
        .allowsHitTesting(false)
    }

    private func badge(_ flash: PressFlash) -> some View {
        VStack(spacing: Space.s) {
            Image(systemName: flash.symbol)
                .font(.symbol((flash.edge == .center ? 64 : 48) * scale))
                .symbolEffect(.bounce, value: flash.count)
                .foregroundStyle(VideoInk.primary)
                .frame(width: 150 * scale, height: 150 * scale)
                .background(VideoInk.scrim, in: .circle)
                .overlay(Circle().stroke(VideoInk.fillStrong, lineWidth: 2))
            if flash.count > 1, flash.edge != .center {
                Text("\(flash.edge == .leading ? "−" : "+")\(flash.count * 10) s")
                    .font(.detailText.weight(.semibold).monospacedDigit())
                    .foregroundStyle(VideoInk.primary)
                    .contentTransition(.numericText())
                    .shadow(color: VideoInk.shadow, radius: 6)
            }
        }
        .animation(.snappy(duration: 0.2), value: flash.count)
    }

    private func alignment(_ edge: PressFlash.Edge) -> Alignment {
        switch edge {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// The dark that lets words and controls read over a picture.
public struct VideoScrim: View {
    public enum Style: Sendable {
        /// Over the whole picture behind its controls: light at the top (the
        /// title), deep at the foot (the timeline). Takes no touches.
        case controls
        /// Rising from the foot behind a band of controls at the bottom of
        /// the screen: past the band's top, and out to the screen's edges.
        case band
        /// Under words at the foot of a picture (a tile's name on its art).
        case caption
    }

    let style: Style

    public init(_ style: Style) { self.style = style }

    public var body: some View {
        switch style {
        case .controls:
            LinearGradient(stops: [.init(color: VideoInk.scrim, location: 0), .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.5), .init(color: VideoInk.shade, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        case .band:
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: VideoInk.dim, location: 0.3),
                                   .init(color: VideoInk.shade, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -Space.xxxl)
                .ignoresSafeArea(edges: [.horizontal, .bottom])
        case .caption:
            LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: VideoInk.shade, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

/// A quiet word over the picture on what a press does (the TV's Up and
/// Down): a chevron the way to press, what it opens, and how it stands.
/// Not a control: it takes no focus.
public struct ControlHint: View {
    let symbol: String
    let title: String
    let detail: String?

    public init(symbol: String, title: String, detail: String? = nil) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Image(systemName: symbol).font(.labelText.weight(.bold)).foregroundStyle(VideoInk.tertiary)
            Text(title).fontWeight(.medium)
            if let detail { Text(detail).foregroundStyle(VideoInk.tertiary) }
        }
        .font(.detailText)
        .foregroundStyle(VideoInk.secondary)
        .shadow(color: VideoInk.shadow, radius: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
    }
}

/// Words in a capsule over the picture: a tab in a row of them, or a quiet
/// action ("Keep the Credits"). Focused, white with dark words and a little
/// larger; selected, a faint fill. Put it in a `Button` with `BareButtonStyle`.
public struct CapsuleLabel: View {
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused

    public init(_ title: String, selected: Bool = false) {
        self.title = title
        self.selected = selected
    }

    public var body: some View {
        let focused = systemFocused || kitFocused
        Text(title)
            .font(.detailText.weight(.semibold))
            .foregroundStyle(focused ? FocusInk.foreground : selected ? VideoInk.primary : VideoInk.secondary)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
            .background(focused ? FocusInk.background : selected ? VideoInk.fillStrong : .clear, in: .capsule)
            .scaleEffect(focused ? 1.06 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.15), value: focused)
    }
}

/// A picture with its name over its foot: Up Next's tiles over the video
/// (`.regular`), the next one beside Info (`.compact`, with a kicker). In a
/// button, focused, it lifts with a white edge.
public struct ArtTile: View {
    public enum Scale: Sendable { case regular, compact }

    let item: BaseItem
    let kind: ArtworkKind
    let width: CGFloat
    let kicker: String?
    let title: String
    let detail: String?
    let scale: Scale
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused

    public init(_ item: BaseItem, kind: ArtworkKind = .backdrop, width: CGFloat, kicker: String? = nil, title: String, detail: String? = nil,
                scale: Scale = .regular) {
        self.item = item
        self.kind = kind
        self.width = width
        self.kicker = kicker
        self.title = title
        self.detail = detail
        self.scale = scale
    }

    public var body: some View {
        let focused = systemFocused || kitFocused
        let compact = scale == .compact
        let corner = compact ? Radius.s : Radius.m
        Artwork(item: item, kind: kind, width: width)
            .frame(width: width, height: width * 9 / 16)
            .overlay { VideoScrim(.caption) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: compact ? 0 : Space.xxs) {
                    if let kicker { Text(kicker).font(.fineText.weight(.semibold)).foregroundStyle(VideoInk.secondary) }
                    Text(title).font(compact ? .smallText.weight(.semibold) : .detailText.weight(.semibold)).lineLimit(compact ? 2 : 1)
                    if let detail {
                        Text(detail).font(compact ? .fineText : .labelText).foregroundStyle(VideoInk.secondary).lineLimit(1)
                    }
                }
                .padding(compact ? Space.s : Space.m)
            }
            .clipShape(.rect(cornerRadius: corner))
            .overlay(RoundedRectangle(cornerRadius: corner).stroke(FocusInk.background, lineWidth: focused ? 5 : 0))
            .foregroundStyle(VideoInk.primary)
            .scaleEffect(focused ? 1.06 : 1)
            .shadowWhen(focused, color: VideoInk.shadow, radius: 22, y: 10)
            .animation(.spring(duration: 0.22, bounce: 0.15), value: focused)
    }
}

// MARK: - Choices

/// One choice of a few, each a card: a picture (or a symbol), a kicker, what
/// it is, a line of facts and what it's about; a countdown along its foot
/// and an accent edge for the one that happens by itself (the end card's
/// Keep Going). Across on the TV, iPad and Mac; on a phone, the picture
/// beside the words. Put it in a `Button` with `BareButtonStyle`, and a
/// few of them in a `ChoiceGroup`.
public struct ChoiceCard: View {
    public enum Picture {
        case art(BaseItem)
        case symbol(String)
    }

    let kicker: String?
    let title: String
    let detail: String?
    let facts: String?
    let about: String?
    let picture: Picture
    let accent: Color?
    /// How much of the countdown is left (0…1); nil: none.
    let progress: Double?
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused

    public init(kicker: String? = nil, title: String, detail: String? = nil, facts: String? = nil, about: String? = nil,
                picture: Picture, accent: Color? = nil, progress: Double? = nil) {
        self.kicker = kicker
        self.title = title
        self.detail = detail
        self.facts = facts
        self.about = about
        self.picture = picture
        self.accent = accent
        self.progress = progress
    }

    private var phone: Bool { Layout.device == .phone }
    /// Lifted and lit when focused: the TV (elsewhere there's no focus to show).
    private var lifts: Bool { Layout.device == .tv && (systemFocused || kitFocused) }

    public var body: some View {
        let artWidth = Layout.pick(tv: 380, mac: 240, pad: 240, phone: 112)
        let stack = phone ? AnyLayout(HStackLayout(spacing: Space.m)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s))
        stack {
            Group {
                switch picture {
                case .art(let item):
                    Artwork(item: item, kind: .landscape, width: artWidth)
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.symbol(Layout.pick(tv: 64, mac: 34, pad: 34, phone: 22), weight: .light))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(VideoInk.fill)
                }
            }
            .frame(width: phone ? artWidth : nil, height: phone ? artWidth * 9 / 16 : nil)
            .frame(maxWidth: phone ? nil : .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(.rect(cornerRadius: Radius.m))
            VStack(alignment: .leading, spacing: Space.xxs) {
                if let kicker {
                    Text(kicker)
                        .textCase(.uppercase)
                        .font((Layout.device == .tv ? Font.labelText : .fineText).weight(.bold))
                        .foregroundStyle(accent ?? VideoInk.tertiary)
                        .contentTransition(.numericText(countsDown: true))
                }
                Text(title).font(.rowTitle.weight(.bold)).lineLimit(2)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.labelText).foregroundStyle(VideoInk.tertiary).lineLimit(2)
                }
                if let facts {
                    Text(facts).font(.labelText.weight(.semibold).monospacedDigit()).foregroundStyle(VideoInk.secondary).lineLimit(1)
                        .padding(.top, Space.xxs)
                }
                if let about, !about.isEmpty {
                    Text(about).font(.labelText).foregroundStyle(VideoInk.secondary).lineLimit(phone ? 2 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Space.xs)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(VideoInk.primary)
        .background(lifts ? VideoInk.fillStrong : VideoInk.fill, in: .rect(cornerRadius: Radius.l))
        .overlay(alignment: .bottom) {
            if let progress, progress > 0 {
                GeometryReader { g in
                    Rectangle().fill(accent ?? VideoInk.primary).frame(width: g.size.width * progress, height: 3)
                        .animation(.linear(duration: 1), value: progress)
                }
                .frame(height: 3)
            }
        }
        .clipShape(.rect(cornerRadius: Radius.l))
        .overlay {
            if let accent, !lifts {
                RoundedRectangle(cornerRadius: Radius.l).stroke(accent, lineWidth: 2)
            }
        }
        .scaleEffect(lifts ? 1.05 : 1)
        .shadowWhen(lifts, color: VideoInk.shadow, radius: 24, y: 12)
        .animation(.easeOut(duration: 0.15), value: lifts)
        .contentShape(.rect)
    }
}

/// A few `ChoiceCard`s: across, all as tall as the tallest (stacked on a phone).
public struct ChoiceGroup<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let layout = Layout.device == .phone ? AnyLayout(VStackLayout(spacing: Space.s)) : AnyLayout(HStackLayout(alignment: .top, spacing: Space.l))
        layout { content }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Layout.pick(tv: 1720, mac: 1100, pad: 1100, phone: .infinity))
    }
}

// MARK: - Timeline

/// The timeline over the picture: how far it's played, and, while scrubbing,
/// the head with a preview of the frame hung over it. The remote moves the
/// head (`head`, the TV); on touch and the Mac, drag along it and let go to
/// seek (`seek`). Positions are fractions of the whole (0…1).
public struct ScrubBar: View {
    let played: Double
    let head: Double?
    let preview: CGImage?
    let label: (Double) -> String
    let seek: ((Double) -> Void)?
    @State private var dragging: Double?

    /// The frame preview over the head.
    static var previewSize: CGSize { CGSize(width: 384 * Layout.pillScale, height: 216 * Layout.pillScale) }
    /// The bar's height, and room above and below it for the head.
    private static let track: CGFloat = 8, scrubbing: CGFloat = 12, height: CGFloat = 34

    /// - Parameter label: the time at a position, under the preview ("42:10").
    public init(played: Double, head: Double? = nil, preview: CGImage? = nil, label: @escaping (Double) -> String, seek: ((Double) -> Void)? = nil) {
        self.played = played
        self.head = head
        self.preview = preview
        self.label = label
        self.seek = seek
    }

    public var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let shown = dragging ?? head
            let size = Self.previewSize
            ZStack(alignment: .leading) {
                Capsule().fill(VideoInk.fillStrong)
                Capsule().fill(shown == nil ? VideoInk.primary : VideoInk.tertiary).frame(width: max(Self.track, clamp(played) * width))
                if let shown {
                    let x = clamp(shown) * width
                    Capsule().fill(VideoInk.primary).frame(width: 4, height: Self.height).offset(x: x - 2)
                    // Hung from its foot, clear of the bar.
                    Color.clear.frame(width: 0, height: 0)
                        .overlay(alignment: .bottom) { previewView(shown).fixedSize() }
                        .position(x: min(max(x, size.width / 2), width - size.width / 2), y: -Self.height)
                }
            }
            .frame(height: shown == nil ? Self.track : Self.scrubbing)
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.12), value: shown == nil)
            .contentShape(.rect)
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in dragging = at(g.location.x, width) }
                    .onEnded { g in
                        seek?(at(g.location.x, width))
                        dragging = nil
                    },
                including: seek == nil ? .none : .all
            )
            #endif
        }
        .frame(height: Self.height)
    }

    private func previewView(_ at: Double) -> some View {
        let size = Self.previewSize
        return VStack(spacing: Space.s) {
            ZStack {
                VideoInk.scrim
                if let preview {
                    Image(decorative: preview, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ProgressView()
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).stroke(VideoInk.primary, lineWidth: 3))
            .shadow(color: VideoInk.shadow, radius: 20, y: 8)
            Text(label(at))
                .font(.rowTitle.monospacedDigit())
                .foregroundStyle(FocusInk.foreground)
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xxs)
                .background(FocusInk.background, in: .capsule)
        }
        // A container of its own: an identifier on the bare stack was
        // stamped on every piece of it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scrub.preview")
    }

    private func clamp(_ f: Double) -> CGFloat { CGFloat(min(1, max(0, f))) }

    private func at(_ x: CGFloat, _ width: CGFloat) -> Double { Double(min(1, max(0, x / max(1, width)))) }
}

// MARK: - Stories

extension KitStory {
    /// The pieces drawn over playing video.
    static var playerStories: [KitStory] { [
        KitStory("glassDisc", group: .controls, name: "Glass disc",
                 summary: "The touch player's buttons: a symbol (or the speaker picker) in a glass circle over the picture. Compact where there's little height.",
                 knobs: [
                    .choice("symbol", "Symbol", ["play.fill", "pause.fill", "gobackward.10", "xmark", "captions.bubble", "ellipsis.circle", "pip.enter"]),
                    .choice("size", "Size", ["small", "regular", "skip", "play"], "small"),
                    .toggle("compact", "Compact"),
                 ],
                 presets: [
                    KitPreset("Small", ["symbol": "captions.bubble"]),
                    KitPreset("Close", ["symbol": "xmark", "size": "regular"]),
                    KitPreset("Skip", ["symbol": "gobackward.10", "size": "skip"]),
                    KitPreset("Play", ["size": "play"]),
                    KitPreset("Play, compact", ["size": "play", "compact": "true", "symbol": "pause.fill"]),
                 ]) { v in
            let size: GlassDiscSize = switch v.string("size") {
            case "regular": .regular
            case "skip": .skip
            case "play": .play
            default: .small
            }
            GlassDisc(v.string("symbol"), size: size, compact: v.bool("compact"))
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
        KitStory("speakerPicker", group: .controls, name: "Speaker picker",
                 summary: "The system's own AirPlay picker, in the player's controls: the system draws, focuses and presents it.") { _ in
            GlassDisc { SpeakerPickerButton(size: Size.iconM) }
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
        KitStory("statusTag", group: .feedback, name: "Status tag",
                 summary: "A short state in a filled capsule over the picture.",
                 knobs: [.text("title", "Title", "Untracked"), .choice("symbol", "Symbol", ["infinity", "moon.zzz", "airplayvideo"])]) { v in
            StatusTag(v.string("title"), systemImage: v.string("symbol"))
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
        KitStory("flash", group: .feedback, name: "Press flash",
                 summary: "A glyph confirming a press over the picture: pause and play in the middle, ±10 s at the sides, counting up for presses in a row.",
                 knobs: [.choice("edge", "Edge", ["center", "leading", "trailing"]), .number("count", "Presses", 1...6, step: 1, 1)],
                 presets: [
                    KitPreset("Pause"),
                    KitPreset("Back 10 s", ["edge": "leading"]),
                    KitPreset("Forward ×3", ["edge": "trailing", "count": "3"]),
                 ]) { v in
            let edge: PressFlash.Edge = switch v.string("edge") {
            case "leading": .leading
            case "trailing": .trailing
            default: .center
            }
            let symbol = switch edge {
            case .leading: "gobackward.10"
            case .trailing: "goforward.10"
            case .center: "pause.fill"
            }
            FlashOverlay(flash: PressFlash(symbol: symbol, edge: edge, count: Int(v.double("count"))))
                .frame(width: Layout.landscapeWidth * 2, height: Layout.landscapeWidth * 0.9)
                .background(KitSamples.videoStill)
        },
        KitStory("videoScrim", group: .media, name: "Video scrim",
                 summary: "The dark that lets words read over a picture: behind the controls, behind a band at the foot, under a tile's words.",
                 knobs: [.choice("style", "Style", ["controls", "band", "caption"])],
                 presets: [KitPreset("Controls"), KitPreset("Band", ["style": "band"]), KitPreset("Caption", ["style": "caption"])]) { v in
            let style: VideoScrim.Style = switch v.string("style") {
            case "band": .band
            case "caption": .caption
            default: .controls
            }
            Artwork(item: KitSamples.movie, kind: .backdrop, width: Layout.landscapeWidth * 1.5)
                .frame(width: Layout.landscapeWidth * 1.5, height: Layout.landscapeWidth * 1.5 * 9 / 16)
                .overlay(alignment: .bottom) {
                    VideoScrim(style).frame(height: style == .band ? Layout.landscapeWidth * 0.4 : nil)
                }
                .clipped()
        },
        KitStory("controlHint", group: .controls, name: "Control hint",
                 summary: "A quiet word on what a press does (the TV's Up and Down): the way to press, what it opens, how it stands. Takes no focus.",
                 knobs: [.choice("symbol", "Symbol", ["chevron.up", "chevron.down"]), .text("title", "Title", "Audio & Subtitles"), .text("detail", "Detail", "English")],
                 presets: [KitPreset("Up"), KitPreset("Down", ["symbol": "chevron.down", "title": "Info", "detail": ""])]) { v in
            ControlHint(symbol: v.string("symbol"), title: v.string("title"), detail: v.optional("detail"))
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
        KitStory("capsuleLabel", group: .controls, name: "Capsule label",
                 summary: "Words in a capsule over the picture: a tab in a row of them, or a quiet action. Focused it turns white; selected, a faint fill.",
                 knobs: [.text("title", "Title", "Info"), .toggle("selected", "Selected"), .focused],
                 presets: [KitPreset("Rest"), KitPreset("Selected", ["selected": "true"]), KitPreset("Focused", ["focused": "true"]),
                           KitPreset("Action", ["title": "Keep the Credits"])]) { v in
            CapsuleLabel(v.string("title"), selected: v.bool("selected"))
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
        KitStory("artTile", group: .cards, name: "Art tile",
                 summary: "A picture with its name over its foot: Up Next over the video, or (compact, with a kicker) the next one beside Info. Focused, it lifts with a white edge.",
                 knobs: [.text("kicker", "Kicker", ""), .text("title", "Title", "E5 · The Lighthouse Keeper"), .text("detail", "Detail", "Coastline · ends 10:58 PM"),
                         .choice("scale", "Scale", ["regular", "compact"]), .focused],
                 presets: [KitPreset("Up Next"), KitPreset("Focused", ["focused": "true"]),
                           KitPreset("Compact", ["scale": "compact", "kicker": "Up Next", "detail": "Coastline"])]) { v in
            let compact = v.string("scale") == "compact"
            ArtTile(KitSamples.episode(), kind: compact ? .landscape : .backdrop, width: compact ? Size.still : Layout.landscapeWidth,
                    kicker: v.optional("kicker"), title: v.string("title"), detail: v.optional("detail"), scale: compact ? .compact : .regular)
                .padding(Space.xl)
                .background(VideoInk.backdrop)
        },
        KitStory("choiceCard", group: .cards, name: "Choice card",
                 summary: "One of a few choices, each a card (the end card's): a picture or a symbol, what it is, its facts and what it's about; the one that happens by itself has an accent edge and a countdown.",
                 knobs: [
                    .text("kicker", "Kicker", "Keep going · in 6 s"),
                    .text("title", "Title", "E6 · Low Tide"),
                    .text("detail", "Detail", "Coastline"),
                    .text("facts", "Facts", "47 min · ★ 8.1 · ends 10:58 PM"),
                    .text("about", "About", "The keeper finds a letter in the lamp room that changes what she knows about the storm."),
                    .choice("picture", "Picture", ["art", "symbol"]),
                    .toggle("accent", "Accent", true),
                    .number("progress", "Countdown", 0...1, 0.7),
                    .focused,
                 ],
                 presets: [
                    KitPreset("Keep going"),
                    KitPreset("Focused", ["focused": "true", "accent": "false", "progress": "0", "kicker": "Something different"]),
                    KitPreset("Done for tonight", ["picture": "symbol", "kicker": "", "title": "Done for tonight", "detail": "The next episode waits on Home",
                                                   "facts": "", "about": "", "accent": "false", "progress": "0"]),
                 ]) { v in
            let picture: ChoiceCard.Picture = v.string("picture") == "symbol" ? .symbol("moon.zzz") : .art(KitSamples.episode())
            ChoiceCard(kicker: v.optional("kicker"), title: v.string("title"), detail: v.optional("detail"), facts: v.optional("facts"),
                       about: v.optional("about"), picture: picture, accent: v.bool("accent") ? Theme.bumper.accent : nil,
                       progress: v.double("progress") > 0 ? v.double("progress") : nil)
                .frame(width: Layout.pick(tv: 420, mac: 280, pad: 280, phone: 340))
                .padding(Space.xl)
                .background(VideoInk.backdrop)
        },
        KitStory("choiceGroup", group: .cards, name: "Choice group",
                 summary: "A few choice cards across, all as tall as the tallest; stacked on a phone.",
                 canvas: CGSize(width: 1100, height: 0)) { _ in
            ChoiceGroup {
                ChoiceCard(kicker: "Keep going", title: "E6 · Low Tide", facts: "47 min · ends 10:58 PM", picture: .art(KitSamples.episode()),
                           accent: Theme.bumper.accent, progress: 0.5)
                ChoiceCard(kicker: "Something different", title: "The Long Harbour", detail: "Film · 2019", picture: .art(KitSamples.movie))
                ChoiceCard(title: "Done for tonight", detail: "Your place is kept on every device", picture: .symbol("moon.zzz"))
            }
            .padding(Space.xl)
            .background(VideoInk.backdrop)
        },
        KitStory("scrubBar", group: .controls, name: "Scrub bar",
                 summary: "The timeline over the picture: how far it's played; while scrubbing, the head and a preview of the frame over it. Drag along it to seek on touch and the Mac.",
                 knobs: [.number("played", "Played", 0...1, 0.35), .toggle("scrubbing", "Scrubbing"), .number("head", "Head", 0...1, 0.6)],
                 presets: [KitPreset("Playing"), KitPreset("Scrubbing", ["scrubbing": "true"]), KitPreset("At the start", ["played": "0"])]) { v in
            ScrubBar(played: v.double("played"), head: v.bool("scrubbing") ? v.double("head") : nil,
                     label: { f in "\(Int(f * 47)):\(String(format: "%02d", Int(f * 47 * 60) % 60))" })
                .frame(width: Layout.landscapeWidth * 1.6)
                .padding(.top, v.bool("scrubbing") ? ScrubBar.previewSize.height + Space.xxxl : 0)
                .padding(Space.l)
                .background(KitSamples.videoStill)
        },
    ] }
}

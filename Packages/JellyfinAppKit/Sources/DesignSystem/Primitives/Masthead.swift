public import JellyfinAPI
public import SwiftUI

/// The top of a page about one thing (an album, an artist, a book): its
/// picture, its name, a line or two about it, and what you can do. Beside
/// the picture on a wide page, under it on a phone. One size per device; no
/// shadow under the picture.
public struct Masthead<Byline: View, Actions: View>: View {
    let item: BaseItem
    let round: Bool
    let title: String
    let facts: String?
    let byline: Byline
    let actions: Actions
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme

    /// `round`: a person's or artist's picture. `byline`: under the name
    /// (an album's artist, as a link). `facts`: "Ambient · 2024".
    public init(_ item: BaseItem, title: String? = nil, round: Bool = false, facts: String? = nil,
                @ViewBuilder byline: () -> Byline, @ViewBuilder actions: () -> Actions) {
        self.item = item
        self.round = round
        self.title = title ?? item.name ?? ""
        self.facts = facts
        self.byline = byline()
        self.actions = actions()
    }

    public var body: some View {
        let wide = width >= MastheadMetrics.wideFrom
        let size = wide ? MastheadMetrics.picture : min(width * 0.72, MastheadMetrics.narrowPicture)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: MastheadMetrics.gap))
                          : AnyLayout(VStackLayout(alignment: .center, spacing: MastheadMetrics.gap / 2))
        layout {
            Artwork(item: item, kind: .poster, width: size)
                .frame(width: size, height: size)
                .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: MastheadMetrics.radius)))
            VStack(alignment: wide ? .leading : .center, spacing: MastheadMetrics.lineGap) {
                Text(title).font(.pageTitleSmall)
                    .tracking(BumperFonts.Tracking.pageTitleSmall)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(3).multilineTextAlignment(wide ? .leading : .center)
                byline
                if let facts { Text(facts).font(.detailText).foregroundStyle(theme.secondaryText) }
                ControlRow { actions }
                    .padding(.top, MastheadMetrics.lineGap)
            }
            .frame(maxWidth: wide ? .infinity : nil, alignment: wide ? .leading : .center)
        }
        .frame(maxWidth: .infinity)
    }
}

extension Masthead where Byline == EmptyView {
    public init(_ item: BaseItem, title: String? = nil, round: Bool = false, facts: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.init(item, title: title, round: round, facts: facts, byline: { EmptyView() }, actions: actions)
    }
}

/// A masthead's sizes, per device.
public enum MastheadMetrics {
    public static let picture = Layout.pick(tv: 420, mac: 260, pad: 260, phone: 300)
    public static let narrowPicture = Layout.pick(tv: 420, mac: 300, pad: 340, phone: 300)
    public static let wideFrom = Layout.pick(tv: 0, mac: 700, pad: 700, phone: 700)
    public static let gap = Layout.pick(tv: 60, mac: 32, pad: 32, phone: 32)
    public static let lineGap = Layout.pick(tv: 14, mac: 8, pad: 8, phone: 8)
    public static let radius = Layout.pick(tv: 20, mac: 10, pad: 10, phone: 10)
    /// A person's round photo, beside their name.
    public static let portrait = Layout.pick(tv: 240, mac: 150, pad: 160, phone: 104)
}

/// The top of a title's page (a film, a show, an episode): its name as its
/// logo, what it is, a few lines about it, and what you can do — at the
/// bottom of the first screen, over the page's backdrop (`Page(backdrop:)`).
/// On an iPhone the backdrop is a band of the art across the top instead,
/// the title sitting on its fade.
public struct TitleMasthead<About: View, Actions: View>: View {
    let item: BaseItem
    let eyebrow: String?
    let small: Bool
    let about: About
    let actions: Actions

    /// `eyebrow`: above the title (an episode's show). `small`: the title a
    /// size down (a show's page, its episode under it). `about`: the facts
    /// and the description (`Facts`, `TitleHeadline`, `TitleProse`, `Badges`).
    public init(_ item: BaseItem, eyebrow: String? = nil, small: Bool = false,
                @ViewBuilder about: () -> About, @ViewBuilder actions: () -> Actions) {
        self.item = item
        self.eyebrow = eyebrow
        self.small = small
        self.about = about()
        self.actions = actions()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if Layout.device == .phone {
                TitleBand(item: item)
                    .padding(.horizontal, -Layout.horizontalMargin)
                    .padding(.bottom, -TitleMastheadMetrics.bandOverlap)
            }
            VStack(alignment: .leading, spacing: TitleMastheadMetrics.gap) {
                if let eyebrow { Eyebrow(text: eyebrow) }
                TitleArt(item: item, small: small)
                VStack(alignment: .leading, spacing: Space.m) { about }
                actions.padding(.top, Space.s)
            }
            .frame(minHeight: TitleMastheadMetrics.height, alignment: .bottomLeading)
        }
        .tvFocusSection()
    }
}

/// A title's description: a few lines, never wider than reads well.
/// `fixed`: keeps its height as it changes (a show's episodes, by
/// focus), so the buttons under it don't move.
public struct TitleProse: View {
    let text: String
    let spoiler: Bool
    let fixed: Bool
    @Environment(\.theme) private var theme

    public init(_ text: String?, spoiler: Bool = false, fixed: Bool = false) {
        self.text = text ?? ""
        self.spoiler = spoiler
        self.fixed = fixed
    }

    public var body: some View {
        Text(text)
            .font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(fixed ? 3 : Truncation.prose)
            .spoilerBlur(spoiler, revealable: true)
            .frame(maxWidth: TitleMastheadMetrics.proseWidth, minHeight: fixed ? TitleMastheadMetrics.fixedProse : nil, alignment: .topLeading)
    }
}

/// A line in the masthead's own voice: an episode's name, a tagline.
public struct TitleHeadline: View {
    let text: String
    @Environment(\.theme) private var theme
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(.lineTitle).foregroundStyle(theme.primaryText).lineLimit(Truncation.line)
    }
}

private struct Eyebrow: View {
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        Text(text).font(.sectionTitle).foregroundStyle(theme.secondaryText).lineLimit(Truncation.line)
    }
}

/// "4K  HDR10  5.1  CC": what the file is.
public struct Badges: View {
    let badges: [String]
    public init(_ badges: [String]) { self.badges = badges }
    public var body: some View {
        if !badges.isEmpty {
            HStack(spacing: Space.m) { ForEach(badges, id: \.self) { Badge($0) } }
        }
    }
}

/// An iPhone's backdrop: a band of the art across the top (under the status
/// bar) that fades into the page.
private struct TitleBand: View {
    let item: BaseItem
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    var body: some View {
        let width = pageWidth + 2 * Layout.horizontalMargin
        Artwork(item: item, kind: .backdrop, width: width)
            .frame(width: width, height: (width * 0.8).rounded())
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: theme.backgroundTop.opacity(Dim.trace), location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: theme.backgroundTop.opacity(Dim.secondary), location: 0.62),
                    .init(color: theme.backgroundTop, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
    }
}

/// A title masthead's sizes, per device.
public enum TitleMastheadMetrics {
    /// The first screen, its content at the bottom: over the backdrop on
    /// the TV, Mac and iPad. An iPhone has the band instead.
    public static let height = Layout.pick(tv: 760, mac: 480, pad: 560, phone: 0)
    public static let gap = Layout.pick(tv: 22, mac: 16, pad: 16, phone: 12)
    /// How far the title sits up into the iPhone's band.
    public static let bandOverlap = Layout.pick(tv: 0, mac: 0, pad: 0, phone: 72)
    public static let proseWidth = Layout.pick(tv: 1100, mac: 640, pad: 680, phone: .infinity)
    /// A show's episode description: its height kept as focus moves.
    public static let fixedProse = Layout.pick(tv: 90, mac: 54, pad: 60, phone: 0)
}

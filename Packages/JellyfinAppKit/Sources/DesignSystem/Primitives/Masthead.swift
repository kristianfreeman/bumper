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
                Text(title).font(.pageTitleSmall).foregroundStyle(theme.primaryText)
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
}

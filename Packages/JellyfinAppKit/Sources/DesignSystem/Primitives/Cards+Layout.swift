public import SwiftUI

/// Cards of one kind in a grid: as many across as the kind allows on this
/// device at this width, one size each. The app's one grid: a library's
/// titles, a genre, an album list, search results, downloads.
public struct CardGrid<Data: RandomAccessCollection, Card: View>: View where Data.Element: Identifiable {
    let kind: CardKind
    let data: Data
    let onReachEnd: (() -> Void)?
    let card: (Data.Element, CGFloat) -> Card
    @Environment(\.pageWidth) private var width

    /// `card` gets each item and the width to draw it at. `onReachEnd`:
    /// the last cards are coming into view (load the next page).
    public init(_ kind: CardKind, _ data: Data, onReachEnd: (() -> Void)? = nil,
                @ViewBuilder card: @escaping (Data.Element, CGFloat) -> Card) {
        self.kind = kind
        self.data = data
        self.onReachEnd = onReachEnd
        self.card = card
    }

    public var body: some View {
        let columns = kind.columns(in: width)
        let cardWidth = kind.width(in: width, columns: columns)
        let lastIDs = Set(data.suffix(columns * 2).map(\.id))
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Layout.cardSpacing, alignment: .top), count: columns),
                  alignment: .leading, spacing: Layout.shelfSpacing) {
            ForEach(data) { item in
                card(item, cardWidth)
                    .id(item.id)
                    .onAppear { if let onReachEnd, lastIDs.contains(item.id) { onReachEnd() } }
            }
        }
        .tvFocusSection()
    }
}

/// Cards of one kind in a row that scrolls sideways, the next one's edge
/// showing at the end. Only for what you act on now (Continue Watching,
/// Next Up, a page's cast and episodes): everything else is a `Line` that
/// opens a `CardGrid`.
public struct CardRow<Data: RandomAccessCollection, Card: View, Trailing: View>: View where Data.Element: Identifiable {
    let kind: CardKind
    let data: Data
    let position: Binding<Data.Element.ID?>?
    let onVisible: (([Data.Element.ID]) -> Void)?
    let trailing: (CGFloat) -> Trailing
    let card: (Data.Element, CGFloat) -> Card
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme

    /// `position`: the card at the row's start, read and set (a show's
    /// episodes jump to a season). `onVisible`: the cards in view, as it scrolls.
    public init(_ kind: CardKind, _ data: Data, position: Binding<Data.Element.ID?>? = nil, onVisible: (([Data.Element.ID]) -> Void)? = nil,
                @ViewBuilder trailing: @escaping (CGFloat) -> Trailing,
                @ViewBuilder card: @escaping (Data.Element, CGFloat) -> Card) {
        self.kind = kind
        self.data = data
        self.position = position
        self.onVisible = onVisible
        self.trailing = trailing
        self.card = card
    }

    public var body: some View {
        let cardWidth = kind.rowWidth(in: width)
        if data.isEmpty {
            // Loading: the cards' places at their real size, so nothing moves.
            HStack(alignment: .top, spacing: Layout.cardSpacing) {
                ForEach(0..<kind.columns(in: width), id: \.self) { _ in
                    RoundedRectangle(cornerRadius: Radius.medium).fill(theme.surface.opacity(Dim.tertiary))
                        .frame(width: cardWidth, height: cardWidth * kind.aspect)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .accessibilityHidden(true)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                    ForEach(data) { card($0, cardWidth) }
                    trailing(cardWidth)
                }
                .scrollTargetLayout()
            }
            .modifier(RowPosition(position: position))
            .onScrollTargetVisibilityChange(idType: Data.Element.ID.self, threshold: 0.6) { onVisible?($0) }
            .scrollTargetBehavior(.viewAligned)
            .rowInMargins()
            .scrollIndicators(.hidden)
            .padding(.horizontal, -Layout.horizontalMargin)        // the row keeps its own margins
            .tvFocusSection()
        }
    }
}

extension CardRow where Trailing == EmptyView {
    public init(_ kind: CardKind, _ data: Data, position: Binding<Data.Element.ID?>? = nil, onVisible: (([Data.Element.ID]) -> Void)? = nil,
                @ViewBuilder card: @escaping (Data.Element, CGFloat) -> Card) {
        self.init(kind, data, position: position, onVisible: onVisible, trailing: { _ in EmptyView() }, card: card)
    }
}

private struct RowPosition<ID: Hashable>: ViewModifier {
    let position: Binding<ID?>?
    func body(content: Content) -> some View {
        if let position { content.scrollPosition(id: position, anchor: .leading) } else { content }
    }
}

/// Things in a line that don't scroll or wrap (a page's buttons, filters):
/// spaced as the page's controls are.
public struct ControlRow<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        HStack(spacing: Layout.pick(tv: 24, mac: 10, pad: 12, phone: 10)) { content }
            .tvFocusSection()
    }
}

/// Controls in a line that may run past the page's edge (a filter's
/// choices, theme swatches): it scrolls sideways, inside the margins.
public struct ScrollingControlRow<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Layout.pick(tv: 20, mac: 10, pad: 12, phone: 10)) { content }
                .padding(.vertical, Layout.pick(tv: 16, mac: 2, pad: 2, phone: 2))
        }
        .scrollIndicators(.hidden)
        .rowInMargins()
        .padding(.horizontal, -Layout.horizontalMargin)
        .tvFocusSection()
    }
}

/// Small tiles in a grid that fills the page's width (numbers on a
/// profile, theme previews): as many across as fit at `minWidth`.
public struct TileGrid<Content: View>: View {
    let size: TileSize
    let content: Content
    @Environment(\.pageWidth) private var width

    public enum TileSize: Sendable {
        /// A number and a word (a stat).
        case small
        /// A preview picture and its name (a theme).
        case medium

        var minWidth: CGFloat {
            switch self {
            case .small: Layout.pick(tv: 260, mac: 160, pad: 160, phone: 140)
            case .medium: Layout.pick(tv: 240, mac: 200, pad: 200, phone: 150)
            }
        }
    }

    public init(_ size: TileSize = .small, @ViewBuilder content: () -> Content) {
        self.size = size
        self.content = content()
    }

    public var body: some View {
        let gap = Layout.pick(tv: 32, mac: 14, pad: 14, phone: 12)
        let columns = max(1, Int((width + gap) / (size.minWidth + gap)))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: columns), alignment: .leading, spacing: gap) {
            content
        }
        .tvFocusSection()
    }
}

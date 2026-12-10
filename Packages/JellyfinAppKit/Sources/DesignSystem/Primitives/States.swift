public import SwiftUI

// A page before its things arrive, and a page with nothing to show. Waiting
// is shown at the real size and shape of what's coming — lines where lines
// will be, cards where cards will be — still (motion while waiting reads as
// flicker), so nothing moves when the real ones arrive. No spinners on a
// page you browse.

/// Nothing here: a symbol, what's missing, what to do about it.
public struct EmptyState<Actions: View>: View {
    let title: String
    let symbol: String
    let message: String?
    let actions: Actions
    @Environment(\.theme) private var theme

    public init(_ title: String, symbol: String, message: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.symbol = symbol
        self.message = message
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: Space.l) {
            Image(systemName: symbol).font(.symbolLarge).foregroundStyle(theme.secondaryText)
            VStack(spacing: Space.s) {
                Text(title).font(.sectionTitle).foregroundStyle(theme.primaryText)
                if let message {
                    Text(message).font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(Truncation.prose)
                }
            }
            .multilineTextAlignment(.center)
            ControlRow { actions }
        }
        .frame(maxWidth: StateMetrics.width)
        .padding(.vertical, StateMetrics.margin)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension EmptyState where Actions == EmptyView {
    public init(_ title: String, symbol: String, message: String? = nil) {
        self.init(title, symbol: symbol, message: message) { EmptyView() }
    }
}

/// Lines to come: their height and a name's width, still.
public struct WaitingLines: View {
    let count: Int
    let single: Bool
    let posters: Bool

    /// `posters`: lines that lead with a fan of posters (Discover's).
    public init(_ count: Int = 6, single: Bool = false, posters: Bool = false) {
        self.count = count
        self.single = single
        self.posters = posters
    }

    public var body: some View {
        LineList((0..<count).map(Slot.init), single: single) { _ in WaitingLine(posters: posters) }
            .accessibilityHidden(true)
    }
}

private struct WaitingLine: View {
    let posters: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: LineMetrics.gap) {
            if posters {
                PosterStack(items: [])
            } else {
                PictureWell(width: LineMetrics.picture, height: LineMetrics.picture, radius: Radius.small)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                Capsule().fill(theme.placeholder).frame(width: LineMetrics.picture * 3, height: Space.m)
                Capsule().fill(theme.placeholder).frame(width: LineMetrics.picture * 2, height: Space.s)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: LineMetrics.height)
        .padding(.horizontal, LineMetrics.inset)
    }
}

/// Cards to come, in a grid or a row of the kind that's coming.
public struct WaitingCards: View {
    let kind: CardKind
    let count: Int
    let row: Bool

    /// `row`: a sideways row (Continue Watching); else a grid.
    public init(_ kind: CardKind, count: Int = 12, row: Bool = false) {
        self.kind = kind
        self.count = count
        self.row = row
    }

    public var body: some View {
        let slots = (0..<count).map(Slot.init)
        Group {
            if row {
                CardRow(kind, slots) { _, width in PlaceholderCard(width: width, aspect: kind.aspect) }
            } else {
                CardGrid(kind, slots) { _, width in PlaceholderCard(width: width, aspect: kind.aspect) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where a picture goes before it's there (or when there's none): the one
/// fill every card, line and cover shows in its place.
public struct PictureWell: View {
    let width: CGFloat?
    let height: CGFloat?
    let radius: CGFloat
    let symbol: String?
    @Environment(\.theme) private var theme

    public init(width: CGFloat? = nil, height: CGFloat? = nil, radius: CGFloat = 0, symbol: String? = nil) {
        self.width = width
        self.height = height
        self.radius = radius
        self.symbol = symbol
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(theme.placeholder)
            .overlay {
                if let symbol { Image(systemName: symbol).font(.symbol).foregroundStyle(theme.tertiaryText) }
            }
            .frame(width: width, height: height)
    }
}

private struct Slot: Identifiable { let id: Int }

extension Theme {
    /// The fill where something will be: a picture not yet loaded, a line or
    /// card to come.
    public var placeholder: Color { primaryText.opacity(Dim.wash) }
}

/// The states' sizes, per device.
public enum StateMetrics {
    /// An empty state's text is no wider than this.
    public static let width = Layout.pick(tv: 900, mac: 460, pad: 520, phone: 340)
    /// Above and below an empty state.
    public static let margin = Layout.pick(tv: 120, mac: 60, pad: 60, phone: 40)
}

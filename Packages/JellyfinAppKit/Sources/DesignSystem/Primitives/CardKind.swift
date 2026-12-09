public import SwiftUI

/// The four card shapes, and how each is sized on each device. Every grid
/// and row asks its kind how many fit and how wide each is: no screen
/// picks a card size of its own.
public enum CardKind: Sendable, Hashable {
    /// 2:3 — films, shows, collections.
    case poster
    /// 16:9 — episodes, Continue Watching, playlists.
    case wide
    /// 1:1 — albums, audiobooks.
    case square
    /// A round picture and a name — people, artists.
    case portrait

    /// Height over width of the picture.
    public var aspect: CGFloat {
        switch self {
        case .poster: 1.5
        case .wide: 9.0 / 16.0
        case .square, .portrait: 1
        }
    }

    /// The narrowest a card of this kind gets before one fewer fits.
    public var minWidth: CGFloat {
        switch self {
        case .poster: Layout.pick(tv: 200, mac: 140, pad: 130, phone: 100)
        case .wide: Layout.pick(tv: 360, mac: 240, pad: 220, phone: 150)
        case .square: Layout.pick(tv: 240, mac: 160, pad: 150, phone: 130)
        case .portrait: Layout.pick(tv: 170, mac: 120, pad: 110, phone: 90)
        }
    }

    /// The most across, however wide the page.
    public var maxColumns: Int {
        switch self {
        case .poster: Layout.device == .tv ? 8 : 10
        case .wide: Layout.device == .tv ? 4 : 6
        case .square: Layout.device == .tv ? 6 : 8
        case .portrait: Layout.device == .tv ? 8 : 12
        }
    }

    /// The fewest across: two on a phone (never one huge card), else one.
    public var minColumns: Int { Layout.device == .phone ? (self == .wide ? 1 : 2) : 1 }

    public func columns(in available: CGFloat) -> Int {
        let n = Int((available + Layout.cardSpacing) / (minWidth + Layout.cardSpacing))
        return max(minColumns, min(maxColumns, n))
    }

    /// Each card's width when `columns` share `available`.
    public func width(in available: CGFloat, columns: Int) -> CGFloat {
        ((available - CGFloat(columns - 1) * Layout.cardSpacing) / CGFloat(columns)).rounded(.down)
    }

    /// A row's cards: as many as fit, less a sliver, so the next one's edge
    /// shows at the end (there's more to the side).
    public func rowWidth(in available: CGFloat) -> CGFloat {
        Layout.rowCardWidth(available, columns: columns(in: available))
    }
}

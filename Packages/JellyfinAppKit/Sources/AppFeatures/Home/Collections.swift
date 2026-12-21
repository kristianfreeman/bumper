import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

// Home and the libraries are built from two things: a few rows of what
// you'd act on now (Continue Watching, Next Up), and a Discover list of
// everything else — a line each, opening that set as a grid.

extension BrowseSection {
    /// Rows of cards on a page: only what you act on now. Everything else
    /// is a line in Discover.
    var isActNow: Bool { ["resume", "nextup"].contains(id) || id.hasPrefix("library-resume") }

    /// What opening it shows: its page (a collection, what's new, a
    /// playlists library, music's grid), else its set as a grid.
    @MainActor func open(_ navigate: NavigateAction) {
        if let set = collection { navigate(.item(set)) }
        else if let grid = musicGrid { navigate(.musicGrid(grid)) }
        else if let spec = arrivalsSpec { navigate(.arrivals(spec)) }
        else if let lib = playlistsLibrary { navigate(.library(lib)) }
        else { navigate(.grid(seeAllSpec)) }
    }

    /// Anything behind it to open.
    var opens: Bool {
        seeAll != nil || arrivalsSpec != nil || playlistsLibrary != nil || collection != nil || musicGrid != nil || !items.isEmpty
    }

    var cardKind: CardKind {
        switch style {
        case .poster: .poster
        case .landscape: .wide
        case .square: .square
        }
    }
}

/// One Discover line: three of its posters and its name — the posters say
/// what's inside; a line of copy under it only repeated the name.
/// Asks for its cards as it comes into view (a line with none goes).
struct DiscoverLine: View {
    let section: BrowseSection
    var onNear: ((String) -> Void)? = nil
    @Environment(\.navigate) private var navigate

    var body: some View {
        Line(section.title, leading: .posters(Array(section.items.prefix(3)))) { section.open(navigate) }
            .accessibilityIdentifier("discover.\(section.id)")
            .onAppear { if section.items.isEmpty { onNear?(section.id) } }
            .equatable(by: DiscoverKey(section))
    }
}

/// What a Discover line shows: it redraws only when that changes.
private struct DiscoverKey: Equatable {
    let id: String, title: String, posters: [String]
    init(_ s: BrowseSection) { id = s.id; title = s.title; posters = s.items.prefix(3).map(\.id) }
}

private extension View {
    func equatable<K: Equatable>(by key: K) -> some View { EquatableBox(key: key, content: self).equatable() }
}

private struct EquatableBox<K: Equatable, Content: View>: View, Equatable {
    let key: K
    let content: Content
    nonisolated static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    var body: some View { content }
}

/// A row of what you act on now: its heading, its cards sideways, "View
/// all" at the end when there's a page behind it.
struct ShelfSection: View, Equatable {
    let section: BrowseSection
    var firstCardFocus: FocusState<Bool>.Binding? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.section == b.section && a.section.title == b.section.title && a.section.subtitle == b.section.subtitle
            && (a.firstCardFocus == nil) == (b.firstCardFocus == nil)
    }

    var body: some View {
        PageSection(section.title, subtitle: section.subtitle, identifier: "collection.\(section.id)") {
            CardRow(section.cardKind, Array(section.items.enumerated()).map { IndexedItem(index: $0.offset, item: $0.element) }) { width in
                if hasMore {
                    ViewAllTile(count: section.total.flatMap { $0 > 0 ? $0 : nil }, width: width, aspect: section.cardKind.aspect) { section.open(navigate) }
                }
            } card: { entry, width in
                card(entry.item, width: width)
                    .accessibilityIdentifier("card.\(section.id).\(entry.item.id)")
                    .reportsFocus(entry.item, row: section.id)
                    .modifier(FirstFocus(binding: entry.index == 0 ? firstCardFocus : nil))
            }
        }
    }

    /// How long it is, or (started) how long's left.
    static func timeLine(_ item: BaseItem, hasResume: Bool = true) -> String? {
        guard let runtime = item.runtime else { return nil }
        guard hasResume, let at = item.resumePosition, at < runtime else { return Facts.runtime(runtime) }
        return Facts.runtime(runtime - at) + " left"
    }

    /// A page behind the row: more than it shows.
    private var hasMore: Bool {
        section.seeAll != nil || section.arrivalsSpec != nil || section.playlistsLibrary != nil || section.collection != nil || section.musicGrid != nil
    }

    @ViewBuilder
    private func card(_ item: BaseItem, width: CGFloat) -> some View {
        switch section.style {
        case .landscape:
            if let arrival = section.arrivals?.first(where: { $0.id == item.id }) {
                ArrivalCard(arrival: arrival, width: width)
            } else if item.kind == .playlist {
                PlaylistCard(playlist: item, width: width)
            } else {
                LandscapeCard(item, width: width) { app.select(item, navigate: navigate) }
                    .contextMenu { ItemContextMenu(item: item) }
            }
        case .poster:
            if section.isActNow {
                // The show, and where you are in it: "S2 · E4 · 23m" (next),
                // "S2 · E4 · 12m left" (started).
                PosterCard(item, width: width, title: item.seriesName ?? item.name,
                           detail: Facts.join([item.episodeLabel, Self.timeLine(item, hasResume: app.hasResume(item))])) {
                    app.select(item, navigate: navigate)
                }
                .contextMenu { ItemContextMenu(item: item) }
            } else {
                PosterCard(item, width: width) { app.select(item, navigate: navigate) }
                    .contextMenu { ItemContextMenu(item: item) }
            }
        case .square:
            switch item.kind {
            case .musicArtist:
                ArtistCard(artist: item) { app.openMusic(item, navigate: navigate) }
                    .contextMenu { MusicContextMenu(item: item) }
            case .musicAlbum, .audio:
                SquareCard(item, subtitle: item.albumArtist ?? item.artistLine, progress: nil, width: width) {
                    app.openMusic(item, navigate: navigate)
                }
                .contextMenu { MusicContextMenu(item: item) }
            default:
                SquareCard(item, subtitle: item.albumArtist, progress: item.progress, width: width) { navigate(.audiobook(item.id)) }
            }
        }
    }
}

/// An item and where it is in its row (the first takes launch focus).
struct IndexedItem: Identifiable {
    let index: Int
    let item: BaseItem
    var id: String { item.id }
}

/// Any set of items as a poster grid (a page of its own lists them).
struct ItemGrid: View {
    let kind: CardKind
    let items: [BaseItem]
    var onReachEnd: (() -> Void)? = nil
    /// Each card's name for tests: "<prefix>.<item id>".
    var identifier = "grid"
    /// Optional focus binding so tvOS letter jumps land focus on the jumped card.
    var focusedItem: FocusState<String?>.Binding? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardGrid(kind, items, onReachEnd: onReachEnd) { item, width in
            Group {
                switch kind {
                case .wide: LandscapeCard(item, width: width) { app.select(item, navigate: navigate) }
                case .square: SquareCard(item, subtitle: item.albumArtist ?? item.artistLine, progress: nil, width: width) { app.select(item, navigate: navigate) }
                case .portrait: ArtistCard(artist: item) { app.openMusic(item, navigate: navigate) }
                case .poster: PosterCard(item, width: width) { app.select(item, navigate: navigate) }
                }
            }
            .contextMenu { ItemContextMenu(item: item) }
            .modifier(ItemFocus(binding: focusedItem, id: item.id))
            .accessibilityIdentifier("\(identifier).\(item.id)")
        }
    }
}

/// Applies `.focused(_:equals:)` only when a page tracks per-item focus (e.g. tvOS letter jump).
struct ItemFocus: ViewModifier {
    let binding: FocusState<String?>.Binding?
    let id: String
    func body(content: Content) -> some View {
        if let binding { content.focused(binding, equals: id) } else { content }
    }
}

/// The last tile of a row: "View all · 124".
struct ViewAllTile: View {
    let count: Int?
    let width: CGFloat
    let aspect: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) { Face(count: count, width: width, aspect: aspect) }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel("View all")
            .accessibilityIdentifier("collection.viewAll")
    }

    private struct Face: View {
        let count: Int?
        let width: CGFloat
        let aspect: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            VStack(spacing: Space.s) {
                Image(systemName: "square.grid.2x2").font(.symbolLarge.weight(.semibold))
                Text("View all").font(.labelText.weight(.semibold))
                if let count { Text(count.formatted()).font(.fineText).opacity(Dim.secondary) }
            }
            .foregroundStyle(focused ? .black : theme.primaryText)
            .frame(width: width, height: width * aspect)
            .background(focused ? Color.white : theme.surface, in: .rect(cornerRadius: Radius.medium))
            .scaleEffect(focused ? Layout.cardLift : 1)
            .animation(Motion.focus, value: focused)
        }
    }
}

/// Applies `.focused` only to the one card that should take launch focus.
struct FirstFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?
    func body(content: Content) -> some View {
        if let binding { content.focused(binding) } else { content }
    }
}

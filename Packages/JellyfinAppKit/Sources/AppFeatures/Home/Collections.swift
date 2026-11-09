import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

/// The page shared by Home and the libraries: a header, then row after row,
/// each sideways through its cards and ending in "View all".
struct CollectionList<Header: View>: View {
    let sections: [BrowseSection]
    /// When set, the first card of the first collection binds to it (launch focus).
    var firstCardFocus: FocusState<Bool>.Binding? = nil
    /// A collection is about to scroll into view: load it if it loads lazily.
    var onNear: ((String) -> Void)? = nil
    /// Home: The queue leads the page.
    var showsQueue = false
    @ViewBuilder var header: () -> Header
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    /// The page's usable width (inside the safe area and margins): cards are sized from it.
    @Environment(\.pageWidth) private var width
    @Environment(\.focusTracker) private var tracker
    @Namespace private var page

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Space.betweenRows) {
                    // Beside the TV's profile corner (pinned over the page);
                    // elsewhere below the navigation bar, which holds it.
                    header()
                        .padding(.horizontal, Layout.horizontalMargin)
                    // Lazy: only the rows near the screen are built. (The TV
                    // built them all once, for two-row grids of different
                    // heights that a lazy stack mis-estimated; every row is one
                    // carousel of the same height now, and forty of them built
                    // at once lagged a 2017 Apple TV.)
                    LazyVStack(alignment: .leading, spacing: Space.betweenRows) {
                        // Launch focus goes to the first card on the page: Queue's when it leads.
                        let queueLeads = showsQueue && !app.queue.isEmpty
                        if queueLeads {
                            QueueSection(store: app.queue, available: width, firstCardFocus: firstCardFocus)
                                .id("queue")
                        }
                        // Before anything has loaded: rows of skeleton cards, so the
                        // page has its shape from the first frame (it used to be the
                        // title alone, centred, then everything jumped into place).
                        if sections.isEmpty && !queueLeads {
                            ForEach(0..<2, id: \.self) { i in
                                CollectionSection(section: BrowseSection(id: "placeholder-\(i)", title: " ", items: [], style: .landscape), available: width)
                                    .accessibilityHidden(true)
                            }
                        }
                        ForEach(sections) { section in
                            // Equatable: a row filling in redraws that row, not every row.
                            CollectionSection(section: section, available: width, firstCardFocus: !queueLeads && section.id == sections.first?.id ? firstCardFocus : nil)
                                .equatable()
                                // Back from the sidebar, focus returns to the row it left.
                                .focusPreferred(tracker?.row == section.id, in: page)
                                .id(section.id)
                                // As it scrolls into view, not as it's built: the
                                // TV builds the whole page at once, and every row
                                // asked for its cards at launch.
                                .onScrollVisibilityChange(threshold: 0.01) { visible in
                                    guard visible else { return }
                                    if section.items.isEmpty { onNear?(section.id) }
                                    prepare(after: section)
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)          // the page's width, loaded or not
                .padding(.top, Space.pageTop)
                .padding(.bottom, Space.xxxl)
            }
            .tvScrollClipDisabled()
            .focusScopeWhereFocused(page)
            .notesScrollActivity()
            .task(id: sections.count) {
                guard app.options.benchmark, sections.count > 1 else { return }
                await Benchmark.scroll(through: sections.map(\.id)) { id in
                    withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }

    /// Rows a little further down start loading now, so they're filled by
    /// the time focus gets there.
    private func prepare(after section: BrowseSection) {
        guard let i = sections.firstIndex(where: { $0.id == section.id }) else { return }
        for next in sections.dropFirst(i + 1).prefix(3) where next.items.isEmpty { onNear?(next.id) }
    }
}

/// One row: its title (and a line of copy) over its cards, sideways as far
/// as they go, "View all" at the end when there's a page behind it.
struct CollectionSection: View, Equatable {
    let section: BrowseSection
    /// Width for the grid (the page's, inside its margins).
    var available: CGFloat = 1600
    var firstCardFocus: FocusState<Bool>.Binding? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme


    /// Four across on the TV (six posters), fewer where the screen's narrower.
    private var columns: Int {
        section.style == .poster ? Layout.columns(available, minWidth: Layout.posterMin, max: 6)
                                 : Layout.columns(available, minWidth: Layout.landscapeMin, max: 4)
    }
    /// The page's first rows lead it (the TV draws them bigger).
    private var lead: BrowseCard.Lead {
        switch section.id {
        case "resume": .posters
        case "nextup": .wide
        default: .none
        }
    }
    private var width: CGFloat { BrowseCard.width(lead, grid: Layout.cardWidth(available, columns: columns)) }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.section == b.section && a.section.title == b.section.title && a.section.subtitle == b.section.subtitle
            && a.available == b.available && (a.firstCardFocus == nil) == (b.firstCardFocus == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RowHeader(section.title, subtitle: section.subtitle, identifier: "collection.\(section.id)")
            if !section.items.isEmpty {
                // One row, sideways, as far as it goes.
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                        ForEach(Array(section.items.enumerated()), id: \.element.id) { i, item in
                            card(item)
                                .accessibilityIdentifier("card.\(section.id).\(item.id)")
                                .reportsFocus(item, row: section.id)
                                .modifier(FirstFocus(binding: i == 0 ? firstCardFocus : nil))
                        }
                        // A page of its own behind the row: at its end.
                        if hasMore {
                            ViewAllTile(count: section.total.flatMap { $0 > 0 ? $0 : nil }, width: width, aspect: aspect) { viewAll() }
                                .accessibilityIdentifier("collection.viewAll")
                        }
                    }
                    .scrollTargetLayout()
                }
                .homeRow()
            } else {
                // Loading: a row of skeleton cards at the real size, so nothing
                // moves when they fill in.
                HStack(spacing: Layout.cardSpacing) {
                    ForEach(0..<columns, id: \.self) { _ in SkeletonCard(width: width, aspect: aspect) }
                }
            }
        }
        .padding(.horizontal, Layout.horizontalMargin)
        .tvFocusSection()
    }

    /// Something behind the row: a query, what's new, playlists, a collection.
    private var hasMore: Bool {
        section.seeAll != nil || section.arrivalsSpec != nil || section.playlistsLibrary != nil || section.collection != nil || section.musicGrid != nil
    }

    private func viewAll() {
        if let set = section.collection { navigate(.item(set)) }
        else if let grid = section.musicGrid { navigate(.musicGrid(grid)) }
        else if let spec = section.arrivalsSpec { navigate(.arrivals(spec)) }
        else if let lib = section.playlistsLibrary { navigate(.library(lib)) }
        else { navigate(.grid(section.seeAllSpec)) }
    }

    private var aspect: CGFloat {
        switch section.style {
        case .landscape: 9.0 / 16.0
        case .poster: 1.5
        case .square: 1
        }
    }

    @ViewBuilder
    private func card(_ item: BaseItem) -> some View {
        if section.style == .square {
            switch item.kind {
            case .musicAlbum, .musicArtist, .audio:
                SquareCard(item, subtitle: item.kind == .musicArtist ? nil : item.albumArtist ?? item.artistLine, progress: nil, width: width) {
                    app.openMusic(item, navigate: navigate)
                }
                .contextMenu { MusicContextMenu(item: item) }
            default:
                SquareCard(item, subtitle: item.albumArtist, progress: item.progress, width: width) { navigate(.audiobook(item.id)) }
            }
        } else if section.style == .landscape, lead == .none, let arrival = section.arrivals?.first(where: { $0.id == item.id }) {
            // "+3 episodes" on the art, "Season 2 · Monday" under the name.
            LandscapeCard(arrival.card, width: width, caption: Arrivals.caption(arrival), badge: Arrivals.badge(arrival)) {
                Arrivals.open(arrival, app: app, navigate: navigate)
            }
            .contextMenu { ItemContextMenu(item: arrival.episode ?? arrival.card) }
        } else if section.style == .landscape, lead == .none, item.kind == .playlist {
            PlaylistCard(playlist: item, width: width)
        } else {
            // Continue Watching names the show; Next Up the show, and where
            // you are in it: "S2 · E4 · 23m".
            let nextUp = section.id == "nextup"
            BrowseCard(item, shape: section.style == .poster ? .poster : .landscape, lead: lead, width: width,
                       title: nextUp || (lead == .posters && item.kind == .episode) ? item.seriesName ?? item.name : nil,
                       detail: nextUp ? [item.episodeLabel, item.runtime.map(MetadataLine.runtimeString)].compactMap { $0 }.joined(separator: " · ") : nil) {
                app.select(item, navigate: navigate)
            }
            .contextMenu { ItemContextMenu(item: item) }
        }
    }
}


extension View {
    /// A row that scrolls sideways (Home, the libraries): inside the page's
    /// margins, its cards coming to rest on the leading margin — under the
    /// row's title, with no cut-off card peeking in at the left. The row's
    /// stack marks its cards with `.scrollTargetLayout()`.
    func homeRow() -> some View {
        scrollTargetBehavior(.viewAligned)
            .rowInMargins()
            .scrollIndicators(.hidden)
            .padding(.horizontal, -Layout.horizontalMargin)        // the row keeps its own margins
    }
}

/// Applies `.focused` only to the one card that should take launch focus.
struct FirstFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?
    func body(content: Content) -> some View {
        if let binding { content.focused(binding) } else { content }
    }
}

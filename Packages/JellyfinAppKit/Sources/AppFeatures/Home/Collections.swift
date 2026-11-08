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
                VStack(alignment: .leading, spacing: 70) {
                    // Beside the TV's profile corner (pinned over the page);
                    // elsewhere below the navigation bar, which holds it.
                    header()
                        .padding(.horizontal, Layout.horizontalMargin)
                    // Lazy: only the rows near the screen are built. (The TV
                    // built them all once, for two-row grids of different
                    // heights that a lazy stack mis-estimated; every row is one
                    // carousel of the same height now, and forty of them built
                    // at once lagged a 2017 Apple TV.)
                    LazyVStack(alignment: .leading, spacing: 80) {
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
                .padding(.top, Platform.isTV ? 40 : 8)
                .padding(.bottom, 120)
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
    private var width: CGFloat {
        // The TV's first row is the page's lead: bigger posters, a bigger open tile.
        if Platform.isTV, section.id == "resume" { return 340 }
        if Platform.isTV, section.id == "nextup" { return 373 }
        return Layout.cardWidth(available, columns: columns)
    }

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
        // The TV's lead rows: Continue Watching as big posters (its open tile
        // the page's hero), Next Up as wide cards with names.
        if Platform.isTV, section.id == "resume" || section.id == "nextup" {
            OpenTile(item, shape: section.id == "resume" ? .poster : .landscape, width: width,
                     title: item.kind == .episode ? item.seriesName ?? item.name : nil,
                     detail: section.id == "nextup" ? [item.episodeLabel, item.runtime.map(MetadataLine.runtimeString)].compactMap { $0 }.joined(separator: " · ") : nil) {
                app.select(item, navigate: navigate)
            }
            .contextMenu { ItemContextMenu(item: item) }
        } else {
            styledCard(item)
        }
    }

    @ViewBuilder
    private func styledCard(_ item: BaseItem) -> some View {
        switch section.style {
        case .landscape:
            if let arrival = section.arrivals?.first(where: { $0.id == item.id }) {
                ArrivalCard(arrival: arrival, width: width)
            } else if item.kind == .playlist {
                PlaylistCard(playlist: item, width: width)
            } else if Platform.isTV {
                // The TV: the focused card opens to its wide art, words on it.
                OpenTile(item, shape: .landscape, width: width) { app.select(item, navigate: navigate) }
                    .contextMenu { ItemContextMenu(item: item) }
            } else {
                LandscapeCard(item, width: width) { app.select(item, navigate: navigate) }
                    .contextMenu { ItemContextMenu(item: item) }
            }
        case .poster:
            if Platform.isTV {
                OpenTile(item, shape: .poster, width: width,
                         title: section.id == "nextup" ? item.seriesName ?? item.name : nil,
                         detail: section.id == "nextup" ? [item.episodeLabel, item.runtime.map(MetadataLine.runtimeString)].compactMap { $0 }.joined(separator: " · ") : nil) {
                    app.select(item, navigate: navigate)
                }
                .contextMenu { ItemContextMenu(item: item) }
            } else if section.id == "nextup" {
                // The show, and where you are in it: "S2 · E4 · 23m".
                PosterCard(item, width: width, title: item.seriesName ?? item.name,
                           detail: [item.episodeLabel, item.runtime.map(MetadataLine.runtimeString)].compactMap { $0 }.joined(separator: " · ")) {
                    app.select(item, navigate: navigate)
                }
                .contextMenu { ItemContextMenu(item: item) }
            } else {
                PosterCard(item, width: width) { app.select(item, navigate: navigate) }
                    .contextMenu { ItemContextMenu(item: item) }
            }
        case .square:
            switch item.kind {
            case .musicAlbum, .musicArtist, .audio:
                SquareCard(item, subtitle: item.kind == .musicArtist ? nil : item.albumArtist ?? item.artistLine, progress: nil, width: width) {
                    app.openMusic(item, navigate: navigate)
                }
                .contextMenu { MusicContextMenu(item: item) }
            default:
                SquareCard(item, subtitle: item.albumArtist, progress: item.progress, width: width) { navigate(.audiobook(item.id)) }
            }
        }
    }
}

/// A row's title, and its line of copy when it has one: the one header for
/// every row on Home and in the libraries. The gap to the cards is the same
/// with a line or without, and on the TV it's wide enough for a focused
/// card's lift, so the card never crowds the title.
struct RowHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// The row's name for tests ("collection.resume"): on the words only,
    /// so the controls beside them keep their own.
    var identifier: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.theme) private var theme

    /// From the header's last line to the top of the cards.
    static var gap: CGFloat { Platform.isTV ? 40 : 14 }

    init(_ title: String, subtitle: String? = nil, identifier: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.identifier = identifier
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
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
    init(_ title: String, subtitle: String? = nil, identifier: String? = nil) { self.init(title, subtitle: subtitle, identifier: identifier) { EmptyView() } }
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

/// A card's shape while its collection loads (same size as the real thing).
struct SkeletonCard: View {
    let width: CGFloat
    let aspect: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 22).fill(theme.surface.opacity(0.5)).frame(width: width, height: width * aspect)
            VStack(alignment: .leading, spacing: 2) {
                Text(" ").font(.labelText)
                Text(" ").font(.fineText)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The last tile of a collection: "View all · 124".
struct ViewAllTile: View {
    let count: Int?
    let width: CGFloat
    let aspect: CGFloat
    let action: () -> Void
    @Environment(\.theme) private var theme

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
            // Sized to the card: the TV's 80 pt circle overflowed a phone's.
            let circle = min(80, max(34, width * aspect * 0.42))
            VStack(spacing: circle * 0.16) {
                Image(systemName: "square.grid.2x2").font(.system(size: circle * 0.42, weight: .semibold))
                    .frame(width: circle, height: circle)
                    .background(focused ? Color.black.opacity(0.08) : theme.primaryText.opacity(0.12), in: .circle)
                VStack(spacing: 1) {
                    Text("View all").font((Layout.device == .phone ? Font.caption : .detailText).weight(.semibold))
                    if let count { Text(count.formatted()).font(Layout.device == .phone ? .caption2 : .labelText).opacity(0.7) }
                }
            }
            .foregroundStyle(focused ? .black : theme.primaryText)
            .frame(width: width, height: width * aspect)
            .background(focused ? Color.white : theme.surface, in: .rect(cornerRadius: 22))
            .scaleEffect(focused ? 1.06 : 1)
            .shadowWhen(focused, color: .black.opacity(0.35), radius: 20, y: 10)
            .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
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

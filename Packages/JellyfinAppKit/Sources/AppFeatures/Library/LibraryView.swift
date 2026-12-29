import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import Observation
import SwiftUI

@MainActor
@Observable
final class LibraryModel {
    private(set) var sections: [BrowseSection] = []
    /// Its rows have come in (or there are none): until then, placeholders.
    private(set) var loadedOnce = false
    /// Because you watched, genres, every collection, the decades (each
    /// loads as it comes into view).
    let shelves = LazyShelves()
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var reloadPending = false

    /// The library's own noun ("shows"), set as it loads.
    private var noun: LibraryWords.Noun = ("title", "titles")
    private var isShows = false

    /// "48 shows, 36 with episodes you haven't seen. The newest is …"
    var lede: String? {
        LibraryWords.lede(all: sections.first(where: { $0.id == "all" })?.total,
                          unwatched: sections.first(where: { $0.id == "unwatched" })?.total ?? (sections.isEmpty ? nil : 0),
                          noun: noun, newest: sections.first(where: { $0.id == "recent" })?.items.first, isShows: isShows)
    }

    func load(library: BaseItem, client: JellyfinClient, collections: [BaseItem] = [], catalog: SearchCatalog? = nil,
              continueWatching: ContinueWatchingFilter = .init(), playedNow: [String: Bool] = [:],
              favoriteNow: [String: Bool] = [:], clearedResume: Set<String> = []) async {
        if isLoading {
            reloadPending = true
            return
        }
        isLoading = true
        defer { isLoading = false }
        repeat {
            reloadPending = false
            await performLoad(library: library, client: client, collections: collections, catalog: catalog,
                              continueWatching: continueWatching, playedNow: playedNow, favoriteNow: favoriteNow, clearedResume: clearedResume)
        } while reloadPending
    }

    /// Reconciles Continue Watching, Unwatched, and Favourites synchronously (0 ms)
    /// after local watched/favourite/resume actions.
    func applyLocalOverrides(continueWatching: ContinueWatchingFilter, playedNow: [String: Bool],
                             favoriteNow: [String: Bool], clearedResume: Set<String>) {
        var updated: [BrowseSection] = []
        for var section in sections {
            switch section.id {
            case "resume":
                section.items = continueWatching.apply(section.items).filter {
                    !(playedNow[$0.id] ?? $0.isPlayed) && !clearedResume.contains($0.id)
                }
                section.total = section.items.count
                if !section.items.isEmpty { updated.append(section) }
            case "unwatched":
                let before = section.items.count
                section.items = section.items.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
                if let total = section.total { section.total = max(0, total - (before - section.items.count)) }
                if !section.items.isEmpty { updated.append(section) }
            case "favorites":
                section.items = section.items.filter { favoriteNow[$0.id] ?? $0.isFavorite }
                if !section.items.isEmpty { updated.append(section) }
            default:
                updated.append(section)
            }
        }
        if updated != sections { sections = updated }
    }

    private func performLoad(library: BaseItem, client: JellyfinClient, collections: [BaseItem], catalog: SearchCatalog?,
                             continueWatching: ContinueWatchingFilter, playedNow: [String: Bool],
                             favoriteNow: [String: Bool], clearedResume: Set<String>) async {
        let key = "library-\(library.id)"
        shelves.cacheKey = "library-lines-\(library.id)"
        await shelves.restore()
        if sections.isEmpty, let cached = await ContentCache.shared.value([BrowseSection].self, for: key) {
            sections = cached
            applyLocalOverrides(continueWatching: continueWatching, playedNow: playedNow, favoriteNow: favoriteNow, clearedResume: clearedResume)
        }
        let types = Self.types(for: library)

        func query(_ sort: [String], _ order: ItemSortOrder = .ascending, filters: [String] = [], limit: Int = 6,
                   count: Bool = false) -> ItemQuery {
            var q = ItemQuery(parentId: library.id, includeItemTypes: types, sortBy: sort, sortOrder: order, limit: limit)
            q.filters = filters
            q.enableTotalRecordCount = count
            return q
        }
        let noun = Self.noun(for: library)
        self.noun = noun
        isShows = library.collectionType == "tvshows"
        // Continue Watching, of this library: a shows library's are episodes.
        var resume = query(["DatePlayed"], .descending, filters: ["IsResumable"], limit: 24, count: false)
        if isShows { resume.includeItemTypes = [.episode] }
        var recentQ = query(["DateCreated", "SortName"], .descending, limit: 12, count: false)
        recentQ.fields = ItemField.card + [.dateCreated]
        var specs: [(String, String, ItemQuery, BrowseSection.Style)] = [
            ("resume", "Continue Watching", resume, .poster),
            ("recent", "Recently added", recentQ, .landscape),
            // Not a row (its page is the button by the title): how many, for both.
            ("all", Self.allTitle(for: library), query(["SortName"], limit: 1, count: true), .landscape),
            ("unwatched", "Haven't seen yet", query(["Random"], filters: ["IsUnplayed"], limit: 6, count: true), .landscape),
            ("favorites", "Your favourites", query(["SortName"], filters: ["IsFavorite"], limit: 6, count: false), .landscape),
            ("top", "Highest rated", query(["CommunityRating", "SortName"], .descending, limit: 6, count: false), .landscape),
            ("released", "Newest releases", query(["PremiereDate", "SortName"], .descending, limit: 6, count: false), .landscape),
        ]
        // Movies: the server's Collections (box sets) as a row, not a tab.
        if library.collectionType == "movies", let boxsets = collections.first {
            var q = ItemQuery(parentId: boxsets.id, includeItemTypes: [.boxSet], sortBy: ["SortName"], limit: 6)
            q.recursive = true
            q.enableTotalRecordCount = false
            specs.insert(("collections", "Collections", q, .landscape), at: min(2, specs.count))
        }
        let fresh = await withTaskGroup(of: (Int, BrowseSection?).self) { group in
            for (i, spec) in specs.enumerated() {
                group.addTask {
                    let isDiscoverPreview = spec.0 != "resume" && spec.0 != "all" && spec.0 != "recent"
                    let fetch: () async -> ItemsPage? = { try? await client.items(spec.2) }
                    let page = isDiscoverPreview ? await MetadataTraffic.asBackground { await fetch() } : await fetch()
                    guard let page else { return (i, nil) }
                    let items: [BaseItem]
                    switch spec.0 {
                    case "resume":
                        items = continueWatching.apply(page.items).filter {
                            !(playedNow[$0.id] ?? $0.isPlayed) && !clearedResume.contains($0.id)
                        }
                    case "unwatched":
                        items = page.items.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
                    case "favorites":
                        items = page.items.filter { favoriteNow[$0.id] ?? $0.isFavorite }
                    default:
                        items = page.items
                    }
                    guard !items.isEmpty else { return (i, nil) }
                    var all = spec.2
                    all.limit = 100
                    all.enableTotalRecordCount = true
                    var section = BrowseSection(id: spec.0, title: spec.1, items: items, style: spec.3, seeAll: all)
                    section.total = spec.2.enableTotalRecordCount ? page.totalRecordCount : (spec.0 == "resume" ? items.count : nil)
                    section.library = library.name
                    Self.narrow(&section, page: page)
                    section.subtitle = LibraryWords.subtitle(spec.0, total: section.total ?? items.count, noun: noun, first: items.first,
                                                             minRating: section.minRating, decade: section.decade)
                    return (i, section)
                }
            }
            var out: [(Int, BrowseSection?)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        if !fresh.isEmpty {
            BlurHashCache.shared.prewarm(fresh.flatMap(\.items))
            sections = fresh
            await ContentCache.shared.store(fresh, for: key)
        }

        loadedOnce = true
        let collectionsLibrary = library.collectionType == "movies" ? collections.first : nil
        shelves.replace(await Shelves.library(library, collections: collectionsLibrary, client: client, catalog: catalog))
    }

    /// The rows that are only an order ("Recently added", "Highest rated",
    /// "Newest releases") opened the whole library re-sorted behind "View
    /// all" — the same 140 shows each time. Each gets a window of its own
    /// without blocking on extra server COUNT(*) round trips.
    nonisolated static func narrow(_ section: inout BrowseSection, page: ItemsPage, now: Date = .now) {
        guard let q = section.seeAll else { return }
        switch section.id {
        case "recent":
            // The shortest window that still fills the row (the row is newest
            // first). Nothing that recent: left as the whole library, newest first.
            let dates = page.items.compactMap(\.dateCreated)
            for window in [CollectionFilter.Added.week, .month, .year] {
                var f = CollectionFilter(base: q, libraryName: "")
                f.added = window
                guard let cutoff = f.addedCutoff(now: now) else { continue }
                let inside = dates.filter { $0 >= cutoff }.count
                if inside >= 8 {
                    section.added = window
                    section.total = inside < page.items.count ? inside : nil
                    return
                }
            }
        case "top":
            section.minRating = 7.5
        case "released":
            section.decade = Calendar.current.component(.year, from: now) / 10 * 10
        default:
            return
        }
    }

    /// "film"/"films", "show"/"shows" — for the copy.
    nonisolated static func noun(for library: BaseItem) -> (singular: String, plural: String) {
        switch library.collectionType {
        case "movies": ("film", "films")
        case "tvshows": ("show", "shows")
        case "boxsets": ("collection", "collections")
        default: ("title", "titles")
        }
    }

    static func allTitle(for library: BaseItem) -> String {
        switch library.collectionType {
        case "movies": "All Movies"
        case "tvshows": "All Shows"
        case "boxsets": "All Collections"
        default: "All"
        }
    }

    nonisolated static func types(for library: BaseItem) -> [ItemKind] {
        switch library.collectionType {
        case "movies": [.movie]
        case "tvshows": [.series]
        case "boxsets": [.boxSet]
        default: []
        }
    }
}

/// A Movies or Shows page: Continue Watching from it, then a list — every
/// title A to Z first, then Discover (recently added, unwatched, genres,
/// collections, decades), each opening its set as a grid.
struct LibraryView: View {
    let library: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var model = LibraryModel()
    @State private var tracker = FocusTracker()
    @FocusState private var firstFocused: Bool

    /// A line of the page's list.
    private enum Entry: Identifiable {
        case all(BrowseSection)
        case discover(BrowseSection)
        var id: String {
            switch self {
            case .all: "all"
            case .discover(let s): s.id
            }
        }
    }

    var body: some View {
        let resume = model.sections.first { $0.isActNow }
        var entries: [Entry] = model.sections.first(where: { $0.id == "all" }).map { [.all($0)] } ?? []
        entries += (model.sections.filter { !$0.isActNow && $0.id != "all" } + model.shelves.sections).map(Entry.discover)
        return Page(library.name ?? "Library", lede: model.lede) {
            if let resume {
                ShelfSection(section: resume, firstCardFocus: $firstFocused).equatable()
            }
            if entries.isEmpty && !model.loadedOnce {
                WaitingLines(8, posters: true)
            }
            LineList(entries) { entry in
                switch entry {
                case .all(let all):
                    // Every one, A to Z, with its filters.
                    Line(LibraryModel.allTitle(for: library), subtitle: all.total.map { "\($0.formatted()), A to Z" },
                         leading: .symbol("square.grid.2x2")) { navigate(.grid(all.seeAllSpec)) }
                        .accessibilityIdentifier("library.all")
                        .modifier(FirstFocus(binding: resume == nil ? $firstFocused : nil))
                case .discover(let section):
                    DiscoverLine(section: section) { id in
                        guard let client = app.session?.client else { return }
                        let catalog = app.searchIndex.snapshot
                        let played = app.playedNow
                        let favorites = app.favoriteNow
                        Task { await model.shelves.near(id, client: client, catalog: catalog, playedNow: played, favoriteNow: favorites) }
                    }
                }
            }
        }
        .environment(\.focusTracker, tracker)
        .task {
            tracker.onDwell = { [app] item in HomeView.prefetch(item, app: app) }
            await reloadLibrary()
        }
        .onChange(of: app.localStateChanges) { _, _ in
            model.applyLocalOverrides(continueWatching: app.continueWatchingFilter, playedNow: app.playedNow,
                                      favoriteNow: app.favoriteNow, clearedResume: app.clearedResume)
        }
        .onChange(of: app.contentChanges) { _, _ in
            Task { await reloadLibrary() }
        }
        .claimsLaunchFocus($firstFocused, ready: !model.sections.isEmpty, key: "library-\(library.id)")
    }

    private func reloadLibrary() async {
        guard let client = app.session?.client else { return }
        await model.load(library: library, client: client, collections: app.collectionLibraries, catalog: app.searchIndex.snapshot,
                         continueWatching: app.continueWatchingFilter, playedNow: app.playedNow,
                         favoriteNow: app.favoriteNow, clearedResume: app.clearedResume)
    }
}

// MARK: - More

/// Libraries without a tab of their own (see SidebarPlan).
struct MoreLibrariesView: View {
    let libraries: [BaseItem]
    @Environment(\.navigate) private var navigate

    var body: some View {
        Page("More") {
            LineList(libraries) { library in
                Line(library.name ?? "Library", leading: .symbol(LibraryIcon.symbol(for: library))) { navigate(.library(library)) }
                    .accessibilityIdentifier("more.\(library.id)")
            }
        }
    }
}

// MARK: - Collection page ("View all")

@MainActor
@Observable
final class CollectionPageModel {
    private(set) var items: [BaseItem] = []
    private(set) var total: Int?
    /// Total across the whole filtered set before a server-side letter jump,
    /// so the page's lede keeps the real count while jumped to e.g. "S".
    private(set) var fullTotal: Int?
    /// Active server-side letter jump (`nameStartsWithOrGreater`), or nil from "#".
    private(set) var startLetter: String?
    private(set) var genres: [String] = []
    private var exhausted = false
    private var loading = false
    /// A new filter or sort on its way: what's shown stays (dimmed) until
    /// the new first page replaces it — no "nothing matches" in between.
    private(set) var refreshing = false
    /// The first page for this filter has come back.
    private(set) var settled = false
    private(set) var loadFailed = false
    private var nextIndex = 0
    private var generation = 0

    var displayedTotal: Int? { fullTotal ?? total }

    /// A fixed list (a Home row's whole length): nothing more to load.
    func show(_ list: [BaseItem]) {
        items = list
        total = list.count
        fullTotal = list.count
        startLetter = nil
        exhausted = true
        settled = true
        generation += 1
    }

    /// Reconciles items synchronously (0 ms) after Mark Watched/Unwatched,
    /// Favourite/Unfavourite, Remove from Continue Watching, or Start Over Next Time.
    func applyLocalOverrides(filter: CollectionFilter, isResume: Bool, isNextUp: Bool,
                             playedNow: [String: Bool], favoriteNow: [String: Bool],
                             clearedResume: Set<String>, continueWatching: ContinueWatchingFilter) {
        let before = items.count
        var filtered = items
        if isResume {
            filtered = continueWatching.apply(filtered).filter {
                !(playedNow[$0.id] ?? $0.isPlayed) && !clearedResume.contains($0.id)
            }
        }
        if isNextUp {
            filtered = filtered.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
        }
        if filter.watched == .unwatched {
            filtered = filtered.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
        } else if filter.watched == .watched {
            filtered = filtered.filter { playedNow[$0.id] ?? $0.isPlayed }
        }
        if filter.favourites {
            filtered = filtered.filter { favoriteNow[$0.id] ?? $0.isFavorite }
        }
        let removed = before - filtered.count
        guard removed > 0 else { return }
        items = filtered
        if let t = total { total = max(0, t - removed) }
        if let ft = fullTotal { fullTotal = max(0, ft - removed) }
    }

    /// The first page for a new filter, replacing what's shown when it lands.
    /// Opened before, the page shows what it had at once (kept on disk) and
    /// the fresh first page replaces it quietly.
    func reload(_ filter: CollectionFilter, client: JellyfinClient, quietly: Bool = false, preserveWindow: Bool = false) async {
        generation += 1
        let generation = generation
        if !preserveWindow {
            startLetter = nil
            fullTotal = nil
        }
        refreshing = !quietly                // quietly (something marked watched): no dim
        var q = filter.query
        q.startIndex = 0
        q.limit = preserveWindow ? max(100, items.count) : 100
        q.nameStartsWithOrGreater = startLetter
        let key = Self.cacheKey(q)
        if items.isEmpty, startLetter == nil, let saved = await ContentCache.shared.value([BaseItem].self, for: key), generation == self.generation {
            items = saved.filter { filter.matches($0) }
        }
        guard let page = try? await client.items(q), generation == self.generation else {
            if generation == self.generation {
                loadFailed = items.isEmpty
                refreshing = false
                settled = true
            }
            return
        }
        loadFailed = false
        let kept = page.items.filter { filter.matches($0) }
        BlurHashCache.shared.prewarm(kept)
        items = kept
        nextIndex = page.items.count
        let clientSide = filter.added != .any || filter.maxMinutes != nil
        total = clientSide ? nil : page.totalRecordCount
        if startLetter == nil { fullTotal = total }
        let pastCutoff = filter.addedCutoff().map { cutoff in page.items.last.map { ($0.dateCreated ?? .distantPast) < cutoff } ?? true } ?? false
        exhausted = page.items.isEmpty || nextIndex >= page.totalRecordCount || pastCutoff
        loading = false
        refreshing = false
        settled = true
        if startLetter == nil {
            await ContentCache.shared.store(Array(page.items.prefix(40)), for: key)
        }
    }

    /// Jumps straight to `letter` in one server request via `nameStartsWithOrGreater`
    /// instead of paging 100 items at a time through thousands of titles.
    func jump(to letter: String, filter: CollectionFilter, client: JellyfinClient) async {
        generation += 1
        let generation = generation
        let target: String? = letter == "#" ? nil : letter
        startLetter = target
        var q = filter.query
        q.startIndex = 0
        q.limit = 100
        q.nameStartsWithOrGreater = target
        guard let page = try? await client.items(q), generation == self.generation else { return }
        let kept = page.items.filter { filter.matches($0) }
        BlurHashCache.shared.prewarm(kept)
        items = kept
        nextIndex = page.items.count
        let clientSide = filter.added != .any || filter.maxMinutes != nil
        total = clientSide ? nil : page.totalRecordCount
        if target == nil { fullTotal = total }
        exhausted = page.items.isEmpty || nextIndex >= page.totalRecordCount
        loading = false
        refreshing = false
        settled = true
    }

    /// A key for a query that's the same at every launch (Swift's hashes aren't).
    static func cacheKey(_ q: ItemQuery) -> String {
        let data = (try? JSONEncoder().encode(q)) ?? Data()
        var hash: UInt64 = 0xcbf29ce484222325                     // FNV-1a
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return "collection-" + String(hash, radix: 16)
    }

    /// Next page: the server filters what it can; when added and length are
    /// checked here, and "added within" stops at the first item older than it.
    func loadMore(_ filter: CollectionFilter, client: JellyfinClient) async {
        guard !loading, !exhausted, !refreshing else { return }
        loading = true
        defer { loading = false }
        let generation = generation
        var q = filter.query
        q.startIndex = nextIndex
        q.limit = 100
        q.nameStartsWithOrGreater = startLetter
        guard let page = try? await client.items(q), generation == self.generation else { return }
        nextIndex += page.items.count
        let kept = page.items.filter { filter.matches($0) }
        BlurHashCache.shared.prewarm(kept)
        items += kept
        let clientSide = filter.added != .any || filter.maxMinutes != nil
        total = clientSide ? nil : page.totalRecordCount
        if startLetter == nil { fullTotal = total }
        let pastCutoff = filter.addedCutoff().map { cutoff in page.items.last.map { ($0.dateCreated ?? .distantPast) < cutoff } ?? true } ?? false
        exhausted = page.items.isEmpty || nextIndex >= page.totalRecordCount || pastCutoff
    }

    func loadGenres(parentId: String?, client: JellyfinClient) async {
        guard genres.isEmpty,
              let list = await MetadataTraffic.asBackground({ try? await client.genres(parentId: parentId).items }) else { return }
        genres = list.compactMap(\.name)
    }
}

/// A whole collection, under a sentence that says what it is — every part
/// of which is a pill you can change, remove or add to, or set by asking.
struct CollectionPage: View {
    let spec: GridSpec
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @State private var filter: CollectionFilter
    @State private var model = CollectionPageModel()
    @State private var asking = false
    @State private var words = ""
    @State private var understood: String?
    @FocusState private var focusedItem: String?
    @Environment(\.pageWidth) private var width

    init(spec: GridSpec) {
        self.spec = spec
        _filter = State(initialValue: spec.filter)
    }

    var body: some View {
        let kind = CollectionPage.kind(of: model.items)
        Page(spec.title, small: true) {
            if spec.items == nil {
                Pill("Ask", systemImage: "mic", size: .small, alwaysShowsTitle: true) { asking = true }
                    .accessibilityIdentifier("filter.ask")
            }
        } content: {
            VStack(alignment: .leading, spacing: PageMetrics.headingGap) {
                if let understood {
                    Text(understood).font(.pageLede).foregroundStyle(theme.secondaryText).transition(.opacity)
                } else if let lede {
                    Text(lede).font(.pageLede).foregroundStyle(theme.secondaryText).transition(.opacity)
                } else if spec.items == nil {
                    // Its line, held open until the total is in: the grid doesn't jump down.
                    Text(" ").font(.pageLede)
                }
                if spec.items == nil {
                    FilterSentence(filter: $filter, genres: model.genres)
                }
            }
            .tvFocusSection()
            if model.items.isEmpty, !model.settled {
                // Nothing yet: cards' places, still, the size the cards will be.
                WaitingCards(.poster, count: 16)
            } else {
                ItemGrid(kind: kind, items: model.items, onReachEnd: loadMore, focusedItem: Platform.isTV ? $focusedItem : nil)
                    .opacity(model.refreshing && model.settled ? Dim.tertiary : 1)      // dimmed for a new filter, not the first load
                    .animation(Motion.change, value: model.refreshing)
            }
            if model.settled, !model.refreshing, model.items.isEmpty {
                if model.loadFailed {
                    EmptyState("Can’t Load \(spec.title)", symbol: "wifi.exclamationmark", message: "Couldn’t reach your server right now.") {
                        Pill("Try Again", systemImage: "arrow.clockwise", prominent: true, alwaysShowsTitle: true) {
                            guard let client = app.session?.client else { return }
                            Task { await model.reload(filter, client: client); applyOverrides() }
                        }
                        .accessibilityIdentifier("collection.retry")
                    }
                } else {
                    EmptyState("Nothing Matches", symbol: "line.3.horizontal.decrease.circle", message: "Try removing a filter.")
                }
            }
        }
        // A to Z: letters down the side (1-request server jump when paged).
        .letterIndex(
            byName ? model.items.map { (id: $0.id, name: $0.name ?? "") } : [],
            complete: !byName || (model.startLetter == nil && (model.total.map { model.items.count >= $0 } ?? false)),
            activeLetter: byName ? model.startLetter : nil,
            onJump: Platform.isTV ? { id in focusItem(id) } : nil
        ) { letter in
            await jump(to: letter)
        }
        .notesScrollActivity()
        .task(id: filter) {
            if let items = spec.items {
                model.show(items)
                applyOverrides()
                return
            }
            guard let client = app.session?.client else { return }
            await model.reload(filter, client: client)
            applyOverrides()
        }
        .task {
            guard let client = app.session?.client else { return }
            await model.loadGenres(parentId: spec.filter.base.parentId, client: client)
        }
        .onChange(of: app.localStateChanges) { _, _ in applyOverrides() }
        .onChange(of: app.contentChanges) { _, _ in
            applyOverrides()
            // Fixed lists and Random-sorted lists ("Haven't seen yet") stay in
            // place via local overrides so marking one item watched doesn't
            // scramble the grid; ordered server lists quietly preserve their window.
            guard spec.items == nil, filter.base.sortBy.first != "Random", let client = app.session?.client else { return }
            Task {
                await model.reload(filter, client: client, quietly: true, preserveWindow: true)
                applyOverrides()
            }
        }
        .alert("What are you in the mood for?", isPresented: $asking) {
            TextField("Something funny from the 80s, under 90 minutes", text: $words)
                .onSubmit { ask(); asking = false }                 // Done on the keyboard (or after dictating) applies it
            Button("Find") { ask() }
            Button("Cancel", role: .cancel) { words = "" }
        } message: {
            Text("Say it or type it.")
        }
        .animation(Motion.change, value: filter)
    }

    /// Posters for films and shows, wide cards for episodes, covers for books and albums.
    static func kind(of items: [BaseItem]) -> CardKind {
        guard let first = items.first else { return .poster }
        switch first.kind {
        case .episode, .video, .musicVideo, .trailer, .playlist: return .wide
        case .audioBook, .musicAlbum, .audio, .book: return .square
        case .musicArtist, .person: return .portrait
        default: return .poster
        }
    }

    /// A card's place while loading.

    /// A line about what's here, under the title.
    private var lede: String? {
        CollectionWords.lede(title: spec.title, filter: filter, total: model.displayedTotal, items: model.items, fixed: spec.items != nil)
    }

    private var byName: Bool { filter.sort == .name && filter.added == .any }

    private var isResumeList: Bool {
        spec.filter.base.filters.contains("IsResumable") || spec.title == "Continue Watching"
    }

    private var isNextUpList: Bool { spec.title == "Next Up" }

    private func applyOverrides() {
        model.applyLocalOverrides(filter: filter, isResume: isResumeList, isNextUp: isNextUpList,
                                  playedNow: app.playedNow, favoriteNow: app.favoriteNow,
                                  clearedResume: app.clearedResume, continueWatching: app.continueWatchingFilter)
    }

    /// Jumps straight to `letter` via a single server request (`nameStartsWithOrGreater`).
    private func jump(to letter: String) async {
        guard spec.items == nil, let client = app.session?.client else { return }
        await model.jump(to: letter, filter: filter, client: client)
        applyOverrides()
    }

    /// Moves Apple TV focus onto the card we just jumped to once it joins the focus tree.
    private func focusItem(_ id: String) {
        Task {
            for _ in 0..<8 where focusedItem != id {
                focusedItem = id
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func loadMore() {
        guard spec.items == nil, let client = app.session?.client else { return }
        let filter = filter
        Task { await model.loadMore(filter, client: client) }
    }

    private func ask() {
        let said = words.trimmingCharacters(in: .whitespaces)
        words = ""
        guard !said.isEmpty else { return }
        let current = filter
        Task {
            switch await app.search.understand(said, in: current, genres: model.genres) {
            case .filter(let next, let changed, _):
                understood = "Showing " + changed.map(next.text).joined(separator: ", ") + "."
                filter = next
            case .title(let term):
                var next = current
                next.searchTerm = term
                understood = "Looking for titles matching “\(term)”."
                filter = next
            }
            TraceFile.write("collection", "ask → \(filter.sentence)")
        }
    }
}

/// "Movies · added this week · unwatched · Filter · Sort: A–Z" —
/// every part a pill that always shows its words. Selecting one opens a
/// row of choices beneath (no menus: focus stays on the page, nothing
/// collapses); picking a choice applies it and closes the row.
struct FilterSentence: View {
    @Binding var filter: CollectionFilter
    @Environment(\.theme) private var theme
    let genres: [String]
    @State private var editing: Editing?
    @FocusState private var focus: Focus?

    enum Editing: Hashable { case part(CollectionFilter.Part), add, sort }
    enum Focus: Hashable { case part(CollectionFilter.Part), add, sort, option(String) }

    var body: some View {
        if Platform.isTV { sentence } else { menus }
    }

    /// iPhone, iPad and Mac: Filter and Sort as menus, then each filter in
    /// use as a chip (its values, and Remove).
    private var menus: some View {
        ScrollingControlRow {
                Menu {
                    ForEach(CollectionFilter.Part.allCases.filter { $0 != .search }, id: \.self) { part in
                        Menu { partMenu(part) } label: { Label(title(part), systemImage: symbol(part)) }
                    }
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                }
                .accessibilityIdentifier("filter.add")
                Menu {
                    Picker("Sort", selection: $filter.sort) {
                        ForEach(CollectionFilter.Sort.allCases, id: \.self) { sort in Text(sortTitle(sort)).tag(sort) }
                    }
                } label: {
                    Label(filter.sortTitle, systemImage: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("filter.sort")
                ForEach(filter.parts, id: \.self) { part in
                    Menu { partMenu(part) } label: {
                        HStack(spacing: Space.s) {
                            Text(filter.text(part))
                            Image(systemName: "xmark").font(.fineText.weight(.bold)).opacity(Dim.secondary)
                        }
                    }
                    .tint(theme.accent)
                    .accessibilityIdentifier("filter.\(part.rawValue)")
                }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(theme.primaryText)
    }

    @ViewBuilder private func partMenu(_ part: CollectionFilter.Part) -> some View {
        ForEach(options(for: part)) { choice in
            Button { apply(choice.id, to: part) } label: {
                if choice.current { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
            }
        }
        if filter.parts.contains(part) {
            Divider()
            Button("Remove", systemImage: "xmark", role: .destructive) { filter.clear(part) }
        }
    }

    private func sortTitle(_ sort: CollectionFilter.Sort) -> String {
        var copy = filter
        copy.sort = sort
        return copy.sortTitle
    }

    /// The TV: "Movies · unwatched · Filter · Sort" — pills that open a row
    /// of choices beneath.
    private var sentence: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            FlowLayout(spacing: Space.l) {
                Text(filter.libraryName)
                    .font(.sectionTitle)
                    .foregroundStyle(theme.secondaryText)
                    .frame(height: 64)
                ForEach(filter.parts, id: \.self) { part in
                    Pill(filter.text(part), systemImage: symbol(part), size: .small, active: true, alwaysShowsTitle: true) { toggle(.part(part)) }
                        .focused($focus, equals: .part(part))
                        .accessibilityIdentifier("filter.\(part.rawValue)")
                }
                Pill("Filter", systemImage: "line.3.horizontal.decrease", size: .small, active: editing == .add, alwaysShowsTitle: true) { toggle(.add) }
                    .focused($focus, equals: .add)
                    .accessibilityIdentifier("filter.add")
                Pill(filter.sortTitle, systemImage: "arrow.up.arrow.down", size: .small, active: editing == .sort, alwaysShowsTitle: true) { toggle(.sort) }
                    .focused($focus, equals: .sort)
                    .accessibilityIdentifier("filter.sort")
            }
            .tvFocusSection()
            if let editing {
                ChoiceRow(choices: choices(for: editing), focus: $focus) { choice in
                    choose(choice, in: editing)
                }
                .tvFocusSection()
                .id(editing)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // Opening a row leaves focus on its pill (Down goes into it); only
        // when one row replaces another under focus (Filter → a part's
        // values) does focus follow into the new row.
        .onChange(of: editing) { _, now in
            if let now, case .option = focus { focusFirstChoice(in: now) }
        }
        .tvExitCommand(perform: editing == nil ? nil : { close() })
    }

    // MARK: Choices

    struct Choice: Identifiable, Hashable {
        let id: String
        let title: String
        var symbol: String? = nil
        var current = false
        var destructive = false
    }

    private func choices(for editing: Editing) -> [Choice] {
        switch editing {
        case .add:
            return CollectionFilter.Part.allCases.filter { $0 != .search && !filter.parts.contains($0) }.map { Choice(id: "add.\($0.rawValue)", title: title($0), symbol: symbol($0)) }
        case .sort:
            return CollectionFilter.Sort.allCases.map { sort in
                var copy = filter
                copy.sort = sort
                return Choice(id: "sort.\(sort.rawValue)", title: copy.sortTitle, current: filter.sort == sort)
            }
        case .part(let part):
            var list = options(for: part)
            if filter.parts.contains(part) { list.append(Choice(id: "remove", title: "Remove", symbol: "xmark", destructive: true)) }
            return list
        }
    }

    private func options(for part: CollectionFilter.Part) -> [Choice] {
        switch part {
        case .search:
            return []
        case .added:
            return [CollectionFilter.Added.week, .month, .year].map { Choice(id: "added.\($0.rawValue)", title: label($0), current: filter.added == $0) }
        case .watched:
            return [Choice(id: "watched.unwatched", title: "Unwatched", current: filter.watched == .unwatched),
                    Choice(id: "watched.watched", title: "Watched", current: filter.watched == .watched)]
        case .favourites:
            return [Choice(id: "favourites.on", title: "Favourites only", current: filter.favourites)]
        case .genre:
            return genres.map { Choice(id: "genre.\($0)", title: $0, current: filter.genre == $0) }
        case .decade:
            return [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950].map { Choice(id: "decade.\($0)", title: "\($0)s", current: filter.decade == $0) }
        case .length:
            return [60, 90, 120, 150].map { Choice(id: "length.\($0)", title: $0 % 60 == 0 ? "Under \($0 / 60) h" : "Under \($0) min", current: filter.maxMinutes == $0) }
        case .rating:
            return [6.0, 7.0, 7.5, 8.0, 8.5].map { Choice(id: "rating.\($0)", title: "\($0.formatted())+", current: filter.minRating == $0) }
        }
    }

    private func choose(_ choice: Choice, in editing: Editing) {
        switch editing {
        case .add:
            if let part = CollectionFilter.Part(rawValue: String(choice.id.dropFirst(4))) {
                withAnimation(Motion.change) { self.editing = .part(part) }   // now pick its value
            }
            return
        case .sort:
            if let sort = CollectionFilter.Sort(rawValue: String(choice.id.dropFirst(5))) { filter.sort = sort }
            close(focusing: .sort)
            return
        case .part(let part):
            if choice.id == "remove" {
                filter.clear(part)
                close(focusing: .add)
                return
            }
            apply(choice.id, to: part)
            close(focusing: .part(part))
        }
    }

    /// "genre.Comedy" → the filter's genre is Comedy.
    private func apply(_ id: String, to part: CollectionFilter.Part) {
        let value = id.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
        switch part {
        case .search: break
        case .added: filter.added = CollectionFilter.Added(rawValue: value) ?? .any
        case .watched: filter.watched = CollectionFilter.Watched(rawValue: value) ?? .any
        case .favourites: filter.favourites = true
        case .genre: filter.genre = value
        case .decade: filter.decade = Int(value)
        case .length: filter.maxMinutes = Int(value)
        case .rating: filter.minRating = Double(value)
        }
    }

    private func toggle(_ e: Editing) {
        withAnimation(Motion.change) { editing = editing == e ? nil : e }
    }

    private func close(focusing target: Focus? = nil) {
        let fallback: Focus? = switch editing {
        case .part(let p): .part(p)
        case .add: .add
        case .sort: .sort
        case nil: nil
        }
        withAnimation(Motion.change) { editing = nil }
        let wanted = target ?? fallback
        Task {
            // The pill may only exist after this render (a part just added),
            // and the closing row takes focus with it: settle it on the pill.
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(40))
                focus = wanted
            }
        }
    }

    private func focusFirstChoice(in editing: Editing) {
        let list = choices(for: editing)
        guard let target = list.first(where: \.current) ?? list.first else { return }
        Task {
            // The row replacing another (Add → a part's values) takes focus
            // away mid-swap; keep placing it until the swap has settled.
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(50))
                guard self.editing == editing else { return }
                if case .option = focus { if focus == .option(target.id) { return } else { continue } }   // it's in the row: leave it
                focus = .option(target.id)
            }
        }
    }

    // MARK: Words

    private func label(_ a: CollectionFilter.Added) -> String {
        switch a {
        case .any: "Any time"
        case .week: "This week"
        case .month: "In the last month"
        case .year: "This year"
        }
    }

    private func title(_ part: CollectionFilter.Part) -> String {
        switch part {
        case .search: "Title"
        case .added: "When added"
        case .watched: "Watched or not"
        case .favourites: "Favourites"
        case .genre: "Genre"
        case .decade: "Decade"
        case .length: "Length"
        case .rating: "Rating"
        }
    }

    private func symbol(_ part: CollectionFilter.Part) -> String {
        switch part {
        case .search: "magnifyingglass"
        case .added: "calendar"
        case .watched: "eye"
        case .favourites: "heart.fill"
        case .genre: "theatermasks"
        case .decade: "clock.arrow.circlepath"
        case .length: "timer"
        case .rating: "star.fill"
        }
    }

    /// One row of choices, scrolling sideways when there are many (genres).
    private struct ChoiceRow: View {
        let choices: [Choice]
        var focus: FocusState<Focus?>.Binding
        let pick: (Choice) -> Void

        var body: some View {
            ScrollingControlRow {
                ForEach(choices) { choice in
                    Pill(choice.title, systemImage: choice.symbol ?? (choice.current ? "checkmark" : "circle"), size: .small,
                         active: choice.current, alwaysShowsTitle: true) { pick(choice) }
                        .focused(focus, equals: .option(choice.id))
                        .accessibilityIdentifier("filter.option.\(choice.id)")
                }
            }
        }
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y + (line > 0 ? 0 : 0)), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

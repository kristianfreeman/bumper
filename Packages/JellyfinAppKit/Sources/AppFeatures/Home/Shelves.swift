import AppCore
import Foundation
import DesignSystem
import Instrumentation
import JellyfinAPI
import Observation

/// Discover's lines past a page's first few — every collection, each genre,
/// "Because you watched", the decades. Each is only a title and where its
/// cards come from until it's about to scroll into view; then it loads
/// (its posters and its line of copy), and one that comes back empty goes.
nonisolated enum Shelves {
    /// Where a row's cards come from.
    enum Source: Codable, Sendable, Hashable {
        case query(ItemQuery)
        /// Like this one (the server's Similar).
        case similar(String)
    }

    /// Preview items fetched for a Discover line (only 3 posters render on the
    /// line; 8 keeps `RowLine` copy rich while cutting payload 3× vs 24).
    /// Tapping the line opens `seeAll` with `limit = 100`.
    static let rowLimit = 8

    // MARK: Home

    /// Home's rows after what's new: because you watched, the best rated,
    /// what you haven't seen, genres, every collection, something different.
    nonisolated static func home(libraries: [BaseItem], collections: BaseItem?, client: JellyfinClient,
                                 catalog: SearchCatalog? = nil) async -> [BrowseSection] {
        await MetadataTraffic.asBackground {
            let movies = libraries.filter { $0.collectionType == "movies" }
            let kinds: [ItemKind] = libraries.contains { $0.collectionType == "tvshows" } ? (movies.isEmpty ? [.series] : [.movie, .series]) : [.movie]
            async let because = becauseYouWatched(parentId: nil, kinds: kinds, client: client, count: 2)
            async let genres = genreRows(parentId: nil, listedIn: libraries.map(\.id), kinds: kinds, client: client, max: 10, prefix: "home", catalog: catalog)
            async let boxsets = collectionRows(collections, client: client, max: 16)

            var rows = await because
            func row(_ id: String, _ title: String, _ subtitle: String?, sort: [String], order: ItemSortOrder = .descending,
                     filters: [String] = [], minRating: Double? = nil, types: [ItemKind] = kinds) -> BrowseSection {
                var q = ItemQuery(includeItemTypes: types, sortBy: sort, sortOrder: order, limit: rowLimit)
                q.filters = filters
                q.minCommunityRating = minRating
                q.enableTotalRecordCount = false
                return shelf("home-\(id)", title, subtitle: subtitle, q)
            }
            if !movies.isEmpty {
                rows.append(row("top", "Highest Rated Films", "Rated 7.5 and up", sort: ["CommunityRating", "SortName"], minRating: 7.5, types: [.movie]))
                rows.append(row("unseen", "Films You Haven't Seen", nil, sort: ["Random"], filters: ["IsUnplayed"], types: [.movie]))
            }
            let g = await genres
            rows += g.prefix(4)
            if let first = await boxsets.first { rows.append(first) }
            rows += g.dropFirst(4).prefix(3)
            rows.append(row("different", "Something Different", "A few at random from everything", sort: ["Random"]))
            rows += await boxsets.dropFirst()
            rows += g.dropFirst(7)
            if !movies.isEmpty {
                rows.append(row("favourites", "Your Favourites", nil, sort: ["SortName"], order: .ascending, filters: ["IsFavorite"]))
            }
            return rows
        }
    }

    // MARK: A library

    /// A Movies or Shows page's rows after its own first few.
    nonisolated static func library(_ library: BaseItem, collections: BaseItem?, client: JellyfinClient,
                                    catalog: SearchCatalog? = nil, now: Date = .now) async -> [BrowseSection] {
        await MetadataTraffic.asBackground {
            let kinds = LibraryModel.types(for: library)
            let movies = library.collectionType == "movies"
            async let because = becauseYouWatched(parentId: library.id, kinds: kinds, client: client, count: 2)
            async let genres = genreRows(parentId: library.id, listedIn: [library.id], kinds: kinds, client: client, max: 20, prefix: library.id, catalog: catalog)
            async let boxsets = movies ? collectionRows(collections, client: client, max: 60) : []

            var rows = await because
            let g = await genres
            rows += g.prefix(5)
            rows += await boxsets.prefix(6)
            rows += g.dropFirst(5)
            // The decades, newest first: what's there from each.
            let decade = Calendar.current.component(.year, from: now) / 10 * 10
            for d in stride(from: decade, through: 1950, by: -10) {
                var q = ItemQuery(parentId: library.id, includeItemTypes: kinds, sortBy: ["Random"], limit: rowLimit)
                q.years = Array(d..<(d + 10))
                var s = shelf("\(library.id)-decade-\(d)", "The \(String(d).suffix(2))s", subtitle: nil, q, line: .decade)
                if d >= 2000 { s.title = "The \(d)s" }
                s.library = library.name
                rows.append(s)
            }
            rows += await boxsets.dropFirst(6)
            return rows
        }
    }

    // MARK: Filling a row

    /// A row's cards, when it comes near, and how many there are in all
    /// (a query's; nil for Similar). Uses the local `SearchCatalog` when
    /// available so Discover previews fill in 0 ms without hitting the server.
    nonisolated static func items(for source: Source, client: JellyfinClient, catalog: SearchCatalog? = nil,
                                  playedNow: [String: Bool] = [:], favoriteNow: [String: Bool] = [:]) async -> (items: [BaseItem], total: Int?) {
        switch source {
        case .query(let q):
            if let catalog, let local = localItems(for: q, in: catalog, playedNow: playedNow, favoriteNow: favoriteNow) {
                return local
            }
            return await MetadataTraffic.asBackground {
                guard let page = try? await client.items(q) else { return ([], nil) }
                return (page.items, q.enableTotalRecordCount ? page.totalRecordCount : nil)
            }
        case .similar(let id):
            return await MetadataTraffic.asBackground {
                ((try? await client.similar(to: id, limit: rowLimit))?.items ?? [], nil)
            }
        }
    }

    /// Evaluates simple Discover preview queries locally from `SearchCatalog`
    /// (0 ms, 0 network requests). Returns nil when the query targets a parent
    /// not indexed as a top-level library (e.g. a BoxSet's child films).
    nonisolated static func localItems(for q: ItemQuery, in catalog: SearchCatalog,
                                       playedNow: [String: Bool] = [:], favoriteNow: [String: Bool] = [:]) -> (items: [BaseItem], total: Int)? {
        guard !catalog.isEmpty else { return nil }
        let kinds = Set(q.includeItemTypes)
        // BoxSet child queries have no includeItemTypes and target a BoxSet parentId.
        guard !kinds.isEmpty else { return nil }
        if let parentId = q.parentId {
            // Only answer locally if this library's items actually carry that parentId in the catalog.
            let hasParent = catalog.entries.contains { $0.item.parentId == parentId && kinds.contains($0.item.kind) }
            guard hasParent else { return nil }
        } else {
            let hasKind = catalog.entries.contains { kinds.contains($0.item.kind) }
            guard hasKind else { return nil }
        }

        let wantedGenres = Set(q.genres.map { $0.lowercased() })
        let wantedYears = q.years.map(Set.init)
        let wantUnplayed = q.filters.contains("IsUnplayed")
        let wantPlayed = q.filters.contains("IsPlayed")
        let wantFavorite = q.filters.contains("IsFavorite")

        var matched: [BaseItem] = []
        for entry in catalog.entries {
            let item = entry.item
            if let parentId = q.parentId, item.parentId != parentId { continue }
            guard kinds.contains(item.kind) else { continue }
            let isPlayed = playedNow[item.id] ?? item.isPlayed
            let isFavorite = favoriteNow[item.id] ?? item.isFavorite
            if wantUnplayed, isPlayed { continue }
            if wantPlayed, !isPlayed { continue }
            if wantFavorite, !isFavorite { continue }
            if !wantedGenres.isEmpty, entry.genresLower.isDisjoint(with: wantedGenres) { continue }
            if let wantedYears, !(item.productionYear.map(wantedYears.contains) ?? false) { continue }
            if let min = q.minCommunityRating, (item.communityRating ?? 0) < min { continue }
            matched.append(item)
        }

        let total = matched.count
        switch q.sortBy.first {
        case "CommunityRating":
            matched.sort { ($0.communityRating ?? 0, $0.name ?? "") > ($1.communityRating ?? 0, $1.name ?? "") }
        case "DateCreated":
            matched.sort { ($0.dateCreated ?? $0.premiereDate ?? .distantPast) > ($1.dateCreated ?? $1.premiereDate ?? .distantPast) }
        case "PremiereDate":
            matched.sort { ($0.premiereDate ?? .distantPast) > ($1.premiereDate ?? .distantPast) }
        case "Random":
            // Best-rated / recognizable items first for crisp 3-poster previews.
            matched.sort { ($0.communityRating ?? 0, $0.productionYear ?? 0) > ($1.communityRating ?? 0, $1.productionYear ?? 0) }
        default:
            matched.sort { ($0.name ?? "") < ($1.name ?? "") }
        }
        let limit = q.limit ?? rowLimit
        return (Array(matched.prefix(limit)), total)
    }

    // MARK: Kinds of row

    /// A row of `q`, with "View all" behind it: the whole of it by name.
    /// Posters: the most colourful, most recognisable art a film has, and
    /// more of them across. (Because You Watched keeps its wide cards.)
    /// `line`: the line under the title, written from the row's films when
    /// they come (`RowLine`); a blank one holds its place until then, so
    /// nothing moves.
    nonisolated static func shelf(_ id: String, _ title: String, subtitle: String?, _ q: ItemQuery, line: RowLine.Kind? = nil) -> BrowseSection {
        var all = q
        all.limit = 100
        all.enableTotalRecordCount = true
        if all.sortBy == ["Random"] { all.sortBy = ["SortName"]; all.sortOrder = .ascending }
        var s = BrowseSection(id: id, title: title, items: [], style: .poster, seeAll: all)
        s.subtitle = subtitle ?? (line == nil ? nil : " ")
        s.source = .query(q)
        s.line = line
        return s
    }

    /// "Because you watched Heat": like the last things finished.
    nonisolated static func becauseYouWatched(parentId: String?, kinds: [ItemKind], client: JellyfinClient, count: Int) async -> [BrowseSection] {
        var q = ItemQuery(parentId: parentId, includeItemTypes: kinds, sortBy: ["DatePlayed"], sortOrder: .descending, limit: count)
        q.filters = ["IsPlayed"]
        q.fields = []
        q.imageTypes = []
        q.enableTotalRecordCount = false
        let played = (try? await client.items(q))?.items ?? []
        return played.map { item in
            var s = BrowseSection(id: "because-\(parentId ?? "home")-\(item.id)", title: "Because You Watched \(item.name ?? "That")", items: [], style: .landscape)
            s.source = .similar(item.id)
            return s
        }
    }

    private struct CachedGenreCounts: Codable, Sendable {
        struct Entry: Codable, Sendable { let name: String; let count: Int }
        let entries: [Entry]
        let savedAt: Date
    }

    /// The genres with the most here, biggest first. Computed in 0 ms from
    /// `SearchCatalog` when available, else cached in `ContentCache` (15 min),
    /// else counted with bounded concurrency in the background so it never
    /// floods a remote server or throttles visible posters.
    nonisolated static func genreRows(parentId: String?, listedIn: [String], kinds: [ItemKind], client: JellyfinClient,
                                      max: Int, prefix: String, catalog: SearchCatalog? = nil) async -> [BrowseSection] {
        let counted: [(name: String, count: Int)]
        if let catalog, let local = localGenreCounts(parentId: parentId, kinds: kinds, in: catalog), !local.isEmpty {
            counted = local
        } else {
            let cacheKey = "genre-counts-v1-\(client.userId ?? "u")-\(prefix)"
            if let cached = await ContentCache.shared.value(CachedGenreCounts.self, for: cacheKey),
               Date.now.timeIntervalSince(cached.savedAt) < 900, !cached.entries.isEmpty {
                counted = cached.entries.map { ($0.name, $0.count) }
            } else {
                // Fetch genre lists across libraries in parallel (not sequentially).
                let allGenres = await withTaskGroup(of: [BaseItem].self) { group in
                    for id in listedIn {
                        group.addTask { (try? await client.genres(parentId: id).items) ?? [] }
                    }
                    var names: [String] = []
                    var seen: Set<String> = []
                    for await list in group {
                        for g in list {
                            guard let name = g.name, !name.isEmpty, seen.insert(name).inserted else { continue }
                            names.append(name)
                        }
                    }
                    return names
                }
                // Count with bounded concurrency (4 at a time, limit=0) instead of
                // blasting 30+ simultaneous COUNT(*) queries over a remote link.
                let fresh = await withTaskGroup(of: (String, Int).self) { group in
                    var next = 0
                    let cap = 4
                    func enqueue() {
                        guard next < allGenres.count else { return }
                        let name = allGenres[next]
                        next += 1
                        group.addTask {
                            var q = ItemQuery(parentId: parentId, includeItemTypes: kinds, limit: 0)
                            q.genres = [name]
                            q.fields = []
                            q.imageTypes = []
                            return (name, (try? await client.items(q))?.totalRecordCount ?? 0)
                        }
                    }
                    for _ in 0..<min(cap, allGenres.count) { enqueue() }
                    var out: [(String, Int)] = []
                    for await r in group {
                        if r.1 > 0 { out.append(r) }
                        enqueue()
                    }
                    return out.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
                }
                if !fresh.isEmpty {
                    let payload = CachedGenreCounts(entries: fresh.map { .init(name: $0.0, count: $0.1) }, savedAt: .now)
                    await ContentCache.shared.store(payload, for: cacheKey)
                }
                counted = fresh
            }
        }
        return counted.prefix(max).map { name, count in
            var q = ItemQuery(parentId: parentId, includeItemTypes: kinds, sortBy: ["Random"], limit: rowLimit)
            q.genres = [name]
            q.enableTotalRecordCount = false      // count is already known
            var s = shelf("genre-\(prefix)-\(name)", name, subtitle: nil, q, line: .genre)
            s.total = count
            return s
        }
    }

    private nonisolated static func localGenreCounts(parentId: String?, kinds: [ItemKind], in catalog: SearchCatalog) -> [(name: String, count: Int)]? {
        guard !catalog.isEmpty else { return nil }
        let kindSet = Set(kinds)
        var counts: [String: Int] = [:]
        var matchedAny = false
        for entry in catalog.entries {
            let item = entry.item
            guard kindSet.contains(item.kind) else { continue }
            if let parentId, item.parentId != parentId { continue }
            matchedAny = true
            for g in item.genres ?? [] where !g.isEmpty {
                counts[g, default: 0] += 1
            }
        }
        guard matchedAny, !counts.isEmpty else { return nil }
        return counts.map { ($0.key, $0.value) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    /// Every collection (box set) as a row of its own, newest first; the
    /// films in each in the order they came out.
    nonisolated static func collectionRows(_ collections: BaseItem?, client: JellyfinClient, max: Int) async -> [BrowseSection] {
        guard let collections else { return [] }
        var q = ItemQuery(parentId: collections.id, includeItemTypes: [.boxSet], sortBy: ["DateCreated", "SortName"], sortOrder: .descending, limit: max)
        q.fields = []
        q.imageTypes = []
        q.enableTotalRecordCount = false
        let sets = (try? await client.items(q))?.items ?? []
        return sets.map { set in
            var films = ItemQuery(parentId: set.id, sortBy: ["ProductionYear", "SortName"], limit: rowLimit)
            films.enableTotalRecordCount = false
            var s = shelf("collection-\(set.id)", set.name ?? "Collection", subtitle: nil, films, line: .collection)
            s.seeAll = nil                        // the collection's own page is behind its name
            s.collection = set
            return s
        }
    }
}

/// Rows that fill as they come into view: the page asks when one is near.
@MainActor
@Observable
final class LazyShelves {
    private(set) var sections: [BrowseSection] = []
    @ObservationIgnored private var asked: Set<String> = []
    /// Where the filled lines are kept between launches, so they show at
    /// once next time (and are refreshed behind them).
    @ObservationIgnored var cacheKey: String?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Lines shown from last launch: refreshed, quietly, as they come near.
    @ObservationIgnored private var stale: Set<String> = []

    /// Last launch's lines, filled, while this launch's are on their way.
    func restore() async {
        guard sections.isEmpty, let cacheKey,
              let cached = await ContentCache.shared.value([BrowseSection].self, for: cacheKey), !cached.isEmpty else { return }
        sections = cached
        stale = Set(cached.map(\.id))
    }
    /// A new set of rows: those already filled keep their cards.
    func replace(_ rows: [BrowseSection]) {
        let filled = Dictionary(sections.filter { !$0.items.isEmpty }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        sections = rows.map { filled[$0.id] ?? $0 }
        asked = asked.intersection(Set(filled.keys))
    }

    /// A row's about to show: its cards (once). Empty, it goes.
    func near(_ id: String, client: JellyfinClient, catalog: SearchCatalog? = nil,
              playedNow: [String: Bool] = [:], favoriteNow: [String: Bool] = [:]) async {
        guard !asked.contains(id), let row = sections.first(where: { $0.id == id }), let source = row.source,
              row.items.isEmpty || stale.contains(id) else { return }
        stale.remove(id)
        asked.insert(id)
        let (items, total) = await Shelves.items(for: source, client: client, catalog: catalog, playedNow: playedNow, favoriteNow: favoriteNow)
        guard let i = sections.firstIndex(where: { $0.id == id }) else { return }
        if items.isEmpty {
            sections.remove(at: i)
            return
        }
        BlurHashCache.shared.prewarm(items)
        var filled = sections[i]
        filled.items = items
        if let line = filled.line {
            // Blank when there's nothing worth saying: the place stays, nothing moves.
            filled.subtitle = RowLine.make(line, items: items, total: filled.total ?? total) ?? " "
        }
        sections[i] = filled
        save()
    }

    /// The filled lines, kept (a burst of fills writes once).
    private func save() {
        guard let cacheKey else { return }
        saving?.cancel()
        saving = Task { [sections] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await ContentCache.shared.store(sections.filter { !$0.items.isEmpty }, for: cacheKey)
        }
    }
}

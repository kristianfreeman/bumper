import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

/// One search for everything: instant, typo-tolerant matches from the on-device
/// catalog index as you type, supplemented in parallel by server results
/// (people, episodes, songs) and — when you describe what you're in the mood
/// for ("funny 80s films I haven't seen") — the library filtered to it above
/// them, with a way into the full collection.
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var localResults: [BaseItem] = []
    @State private var serverTitles: [BaseItem] = []
    @State private var people: [BaseItem] = []
    @State private var episodes: [BaseItem] = []
    @State private var songs: [BaseItem] = []
    @State private var searching = false
    @State private var understood: Understood?

    struct Understood: Equatable {
        let words: String
        let filter: CollectionFilter
        var items: [BaseItem]
        let fromService: Bool
    }

    private var mergedTitles: [BaseItem] {
        guard !serverTitles.isEmpty else { return localResults }
        guard !localResults.isEmpty else { return serverTitles }
        var seen = Set(localResults.map(\.id))
        var out = localResults
        for item in serverTitles where seen.insert(item.id).inserted { out.append(item) }
        return out
    }

    private var grouped: [(String, [BaseItem], CardKind)] {
        let titles = mergedTitles
        return [
            // Films, shows and people first; music & books next; episodes (many per show) last.
            ("Movies", titles.filter { $0.kind == .movie }, .poster),
            ("Shows", titles.filter { $0.kind == .series }, .poster),
            ("People", people, .portrait),
            ("Collections", titles.filter { $0.kind == .boxSet }, .poster),
            ("Playlists", titles.filter { $0.kind == .playlist }, .poster),
            ("Artists", titles.filter { $0.kind == .musicArtist }, .portrait),
            ("Albums", titles.filter { $0.kind == .musicAlbum }, .square),
            ("Audiobooks", titles.filter { $0.kind == .audioBook }, .square),
            ("Songs", songs, .square),
            ("Videos", titles.filter { $0.kind == .video }, .wide),
            ("Episodes", episodes, .wide),
        ].filter { !$0.1.isEmpty }
    }

    var body: some View {
        Page(Platform.isTV ? nil : "Search", keepsBar: true) {      // the TV's keyboard heads its own
            if let understood, understood.words == term {
                UnderstoodSection(understood: understood)
            }
            ForEach(grouped, id: \.0) { title, items, kind in
                PageSection(title, identifier: "search.section.\(title.lowercased())") {
                    CardRow(kind, items) { item, width in card(item, kind: kind, width: width) }
                }
            }
            if !term.isEmpty && grouped.isEmpty && understood == nil {
                Group {
                    if searching {
                        WaitingCards(.poster, count: 6, row: true)
                            .accessibilityIdentifier("search.loading")
                    } else {
                        EmptyState("No Results", symbol: "magnifyingglass", message: "Nothing matches “\(term)”. Check the spelling, or try a title, a person or a genre.")
                    }
                }
            }
        }
        .onAppear {
            // Tests: `-searchQuery <words>` types for you.
            if query.isEmpty, let initial = app.options.searchQuery { query = initial }
            runLocalSearch(for: term)
        }
        .task {
            // Pre-warm the smart-search health check and ensure the local
            // catalog index is hydrated and up to date in the background.
            async let warm: Void = app.search.warmUp()
            async let index: Void = app.refreshSearchIndex()
            _ = await (warm, index)
            if !term.isEmpty { runLocalSearch(for: term) }
        }
        .onChange(of: query) { _, _ in
            let current = term
            if understood?.words != current { understood = nil }
            runLocalSearch(for: current)
        }
        .task(id: query) {
            let current = term
            guard !current.isEmpty, let client = app.session?.client else {
                clearAll()
                return
            }
            // Instant 0 ms local match on every keystroke.
            runLocalSearch(for: current)
            // Single-character queries ("M", "9", "X") stay strictly local so
            // Jellyfin never runs a full-table scan for a 1-letter LIKE query.
            guard current.count >= 2 else {
                searching = false
                return
            }
            searching = true
            defer { searching = false }

            // Server supplement and smart-search intent run in parallel — slow
            // episode scans never delay movies, shows, people or smart filters.
            async let supplement: Void = debouncedSupplement(current, client: client)
            async let smart: Void = debouncedUnderstand(current, client: client)
            _ = await (supplement, smart)
        }
        .onChange(of: app.localStateChanges) { _, _ in
            guard var current = understood else { return }
            let snapshot = app.searchIndex.snapshot
            if !snapshot.isEmpty {
                current.items = Array(snapshot.filter(current.filter, limit: 8, playedNow: app.playedNow, favoriteNow: app.favoriteNow))
            } else {
                current.items = current.items.filter { item in
                    if current.filter.watched == .unwatched, app.isPlayed(item) { return false }
                    if current.filter.watched == .watched, !app.isPlayed(item) { return false }
                    if current.filter.favourites, !app.isFavorite(item) { return false }
                    return true
                }
            }
            understood = current
        }
        .searchable(text: $query, prompt: "Titles, people, or what you're in the mood for")
    }

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    private func clearAll() {
        localResults = []
        serverTitles = []
        people = []
        episodes = []
        songs = []
        understood = nil
        searching = false
    }

    /// Synchronous (< 1 ms) local index lookup. Also filters already-loaded
    /// server sections locally so typing never flashes stale rows.
    private func runLocalSearch(for current: String) {
        guard !current.isEmpty else {
            clearAll()
            return
        }
        localResults = app.searchIndex.snapshot.search(current)
        if !serverTitles.isEmpty { serverTitles = serverTitles.filter { SearchMatcher.score($0, for: current) > 0 } }
        if !people.isEmpty { people = people.filter { SearchMatcher.score($0, for: current) > 0 } }
        if !episodes.isEmpty { episodes = episodes.filter { SearchMatcher.score($0, for: current) > 0 } }
        if !songs.isEmpty { songs = songs.filter { SearchMatcher.score($0, for: current) > 0 } }
    }

    private func debouncedSupplement(_ current: String, client: JellyfinClient) async {
        try? await Task.sleep(for: .milliseconds(140))
        guard !Task.isCancelled else { return }
        await supplementFromServer(current, client: client)
    }

    private func debouncedUnderstand(_ current: String, client: JellyfinClient) async {
        guard current.count >= 3 else { return }
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        await understand(current, client: client)
    }

    /// Queries server-only kinds sequentially (respecting Jellyfin's concurrency
    /// quirk) and publishes each kind as soon as it arrives.
    private func supplementFromServer(_ current: String, client: JellyfinClient) async {
        // Cold start (before the index finished loading) or no local match
        // (e.g. a title just added to the server): ask the server for titles too.
        if app.searchIndex.snapshot.isEmpty || localResults.isEmpty {
            if let found = try? await client.searchTitles(current), !Task.isCancelled {
                serverTitles = SearchMatcher.rank(found, for: current)
            }
        }
        guard !Task.isCancelled else { return }

        if let foundPeople = try? await client.searchPeople(current, limit: 12), !Task.isCancelled {
            people = SearchMatcher.rank(foundPeople, for: current)
        }
        guard !Task.isCancelled else { return }

        if let foundEpisodes = try? await client.searchEpisodes(current, limit: 24), !Task.isCancelled {
            episodes = SearchMatcher.rank(foundEpisodes, for: current)
        }
        guard !Task.isCancelled else { return }

        let hasMusic = app.libraries.contains { $0.collectionType == "music" }
            || app.searchIndex.snapshot.entries.contains { $0.item.kind == .musicAlbum || $0.item.kind == .musicArtist }
        if hasMusic, let foundSongs = try? await client.searchSongs(current, limit: 24), !Task.isCancelled {
            songs = SearchMatcher.rank(foundSongs, for: current)
        }

        TraceFile.write("search", "“\(current)”: local \(localResults.count) · people \(people.count) · episodes \(episodes.count) · songs \(songs.count)")
    }

    private func understand(_ current: String, client: JellyfinClient) async {
        let snapshot = app.searchIndex.snapshot
        let everything = CollectionFilter(base: ItemQuery(includeItemTypes: [.movie, .series]), libraryName: "Everything")
        guard case .filter(let filter, _, let fromService) = await app.search.understand(current, in: everything, genres: snapshot.genres),
              !Task.isCancelled else {
            understood = nil
            return
        }
        let items: [BaseItem]
        if !snapshot.isEmpty {
            items = snapshot.filter(filter, limit: 40, playedNow: app.playedNow, favoriteNow: app.favoriteNow)
        } else {
            var q = filter.query
            q.limit = 40
            items = ((try? await client.items(q).items) ?? []).filter { filter.matches($0) }
        }
        guard !Task.isCancelled else { return }
        TraceFile.write("search", "“\(current)” → \(filter.sentence) (\(items.count))")
        understood = Understood(words: current, filter: filter, items: Array(items.prefix(8)), fromService: fromService)
    }

    @ViewBuilder
    private func card(_ item: BaseItem, kind: CardKind, width: CGFloat) -> some View {
        switch kind {
        case .wide:
            LandscapeCard(item, width: width, kind: .still) { app.select(item, navigate: navigate) }
                .contextMenu { ItemContextMenu(item: item) }
        case .square:
            SquareCard(item, subtitle: item.albumArtist ?? item.artists?.first, progress: item.kind == .audioBook ? item.progress : nil, width: width) {
                app.select(item, navigate: navigate)
            }
        case .portrait:
            PersonCard(Person(id: item.id, name: item.name, role: nil, primaryImageTag: item.imageTags?["Primary"])) {
                app.select(item, navigate: navigate)
            }
        case .poster:
            PosterCard(item, width: width) { app.select(item, navigate: navigate) }
                .contextMenu { ItemContextMenu(item: item) }
        }
    }
}

/// "Movies · unwatched · comedy · from the 1980s" — eight of them, and the rest.
private struct UnderstoodSection: View {
    let understood: SearchView.Understood
    @Environment(\.navigate) private var navigate

    var body: some View {
        PageSection(understood.filter.parts.map(understood.filter.text).joined(separator: " · ").capitalizedFirst,
                    subtitle: understood.items.isEmpty ? "Nothing in your library fits that yet."
                        : "From your \(understood.filter.libraryName == "Everything" ? "library" : understood.filter.libraryName.lowercased()).",
                    identifier: "search.understood") {
            if !understood.items.isEmpty {
                Pill("View All", systemImage: "square.grid.2x2", size: .small) {
                    navigate(.grid(GridSpec(title: understood.words.capitalizedFirst, filter: understood.filter)))
                }
                .accessibilityIdentifier("search.viewAll")
            }
        } content: {
            if !understood.items.isEmpty {
                ItemGrid(kind: .poster, items: understood.items)
            }
        }
        .accessibilityValue(understood.fromService ? "service" : "device")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

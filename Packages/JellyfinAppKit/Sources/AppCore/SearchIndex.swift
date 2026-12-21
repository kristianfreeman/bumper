public import Foundation
public import JellyfinAPI
import Instrumentation
import Synchronization

/// Fast, typo-tolerant on-device matching for titles, original titles, artists,
/// and years. Normalizes case, diacritics, apostrophes, punctuation and leading
/// articles ("The", "A", "An") so partial prefixes, missing hyphens ("spiderman"),
/// acronyms ("lotr"), word-reorders ("knight dark") and typos ("shawsank") all
/// match reliably in under a millisecond.
public enum SearchMatcher {
    public struct NormalizedText: Sendable, Equatable {
        /// Lowercased, diacritic-folded alphanumeric tokens (apostrophes elided inside words).
        public let words: [String]
        /// `words` with a leading English article removed when more than one word exists.
        public let strippedWords: [String]
        public let joined: String
        public let stripped: String
        /// All tokens concatenated with no separator ("spiderman", "walle", "mash").
        public let compact: String
        public let strippedCompact: String
        /// First character of each word ("tlotr", "lotr", "iasip").
        public let acronym: String
        public let strippedAcronym: String

        public init(_ raw: String) {
            let folded = raw
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "‘", with: "'")
            // Strip apostrophes inside/next to alphanumeric words ("It's" → "its", "Ocean's" → "oceans").
            var words: [String] = []
            var current = ""
            for scalar in folded.unicodeScalars {
                if CharacterSet.alphanumerics.contains(scalar) {
                    current.unicodeScalars.append(scalar)
                } else if scalar == "'" {
                    // Keep joining around apostrophes so contractions stay one token.
                    continue
                } else {
                    if !current.isEmpty {
                        words.append(current)
                        current.removeAll(keepingCapacity: true)
                    }
                }
            }
            if !current.isEmpty { words.append(current) }

            let articles: Set<String> = ["the", "a", "an"]
            let strippedWords: [String] = if words.count > 1, let first = words.first, articles.contains(first) {
                Array(words.dropFirst())
            } else {
                words
            }

            self.words = words
            self.strippedWords = strippedWords
            self.joined = words.joined(separator: " ")
            self.stripped = strippedWords.joined(separator: " ")
            self.compact = words.joined()
            self.strippedCompact = strippedWords.joined()
            self.acronym = String(words.compactMap(\.first))
            self.strippedAcronym = String(strippedWords.compactMap(\.first))
        }

        public var isEmpty: Bool { words.isEmpty }
    }

    public struct Entry: Sendable {
        public let item: BaseItem
        public let primary: NormalizedText
        public let secondary: [(text: NormalizedText, penalty: Int)]
        public let yearString: String?
        public let genresLower: Set<String>
        public let sortKey: String

        public init(_ item: BaseItem) {
            self.item = item
            let primary = NormalizedText(item.name ?? "")
            self.primary = primary
            var secondary: [(NormalizedText, Int)] = []
            var seen: Set<String> = [primary.joined]
            func add(_ raw: String?, penalty: Int) {
                guard let raw, !raw.isEmpty else { return }
                let norm = NormalizedText(raw)
                guard !norm.isEmpty, seen.insert(norm.joined).inserted else { return }
                secondary.append((norm, penalty))
            }
            add(item.originalTitle, penalty: 20)
            add(item.seriesName, penalty: 30)
            add(item.albumArtist, penalty: 40)
            for artist in item.artists ?? [] { add(artist, penalty: 45) }
            add(item.album, penalty: 50)
            self.secondary = secondary
            self.yearString = item.productionYear.map(String.init)
            self.genresLower = Set((item.genres ?? []).map { $0.lowercased() })
            self.sortKey = primary.stripped
        }
    }

    /// Scores `entry` against `query`. Returns `0` for no match; higher is better.
    public static func score(_ entry: Entry, against query: NormalizedText) -> Int {
        guard !query.isEmpty else { return 0 }

        var best = scoreText(entry.primary, against: query)
        for (sec, penalty) in entry.secondary {
            let s = scoreText(sec, against: query)
            if s > 0 { best = max(best, max(1, s - penalty)) }
        }

        // Year-assisted matching: "batman 1989" boosts Batman (1989), and a bare
        // 4-digit year ("2001") matches both titles and films released that year.
        if let year = entry.yearString {
            if query.words.count == 1, query.words[0] == year {
                best = max(best, 450)
            } else if query.words.count >= 2, let yearIdx = query.words.firstIndex(of: year) {
                var withoutYear = query.words
                withoutYear.remove(at: yearIdx)
                let subQuery = NormalizedText(withoutYear.joined(separator: " "))
                if !subQuery.isEmpty {
                    var sub = scoreText(entry.primary, against: subQuery)
                    for (sec, penalty) in entry.secondary {
                        let s = scoreText(sec, against: subQuery)
                        if s > 0 { sub = max(sub, max(1, s - penalty)) }
                    }
                    if sub > 0 { best = max(best, sub + 80) }
                }
            }
        }

        return best
    }

    /// Convenience scoring directly on a `BaseItem` and raw query string.
    public static func score(_ item: BaseItem, for term: String) -> Int {
        score(Entry(item), against: NormalizedText(term))
    }

    /// Ranks `items` best-first for `term`, preserving original order on ties.
    public static func rank(_ items: [BaseItem], for term: String) -> [BaseItem] {
        let q = NormalizedText(term)
        guard !q.isEmpty else { return items }
        return items.enumerated()
            .map { (offset: $0.offset, item: $0.element, score: score(Entry($0.element), against: q)) }
            .sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.offset < b.offset
            }
            .map(\.item)
    }

    private static func scoreText(_ text: NormalizedText, against q: NormalizedText) -> Int {
        guard !text.isEmpty, !q.isEmpty else { return 0 }

        // Single-character queries ("M", "9", "X"): strict exact or prefix only.
        if q.compact.count == 1 {
            let c = q.compact
            if text.stripped == c || text.joined == c { return 1000 }
            if text.stripped.hasPrefix(c) || text.joined.hasPrefix(c) {
                return 860 + compactnessBonus(queryLen: 1, textLen: text.stripped.count)
            }
            return 0
        }

        // 1. Exact match (ignoring articles, punctuation, hyphens, accents).
        if text.stripped == q.stripped || text.joined == q.joined
            || text.strippedCompact == q.strippedCompact || text.compact == q.compact {
            return 1000
        }

        // 2. Prefix match on title or compact form ("spiderman" → "Spider-Man: ...").
        if text.stripped.hasPrefix(q.stripped) || text.joined.hasPrefix(q.joined)
            || text.strippedCompact.hasPrefix(q.strippedCompact) || text.compact.hasPrefix(q.compact) {
            return 900 + compactnessBonus(queryLen: q.strippedCompact.count, textLen: text.strippedCompact.count)
        }

        // 3. Ordered word-prefix match ("lord rings" → "The Lord of the Rings", "dark kni" → "The Dark Knight").
        if matchesWordPrefixesInOrder(q.strippedWords, in: text.words)
            || (q.words.count != q.strippedWords.count && matchesWordPrefixesInOrder(q.words, in: text.words)) {
            return 820 + compactnessBonus(queryLen: q.strippedCompact.count, textLen: text.strippedCompact.count)
        }

        // 4. Unordered word-prefix match ("knight dark" → "The Dark Knight").
        if q.words.count >= 2, matchesWordPrefixesUnordered(q.words, in: text.words) {
            return 740 + compactnessBonus(queryLen: q.compact.count, textLen: text.strippedCompact.count)
        }

        // 5. Acronym match ("lotr" → "The Lord of the Rings", "got" → "Game of Thrones").
        if q.words.count == 1, q.compact.count >= 2, q.compact.count <= 8 {
            if text.strippedAcronym == q.compact || text.acronym == q.compact {
                return 700
            }
            if q.compact.count >= 3, text.strippedAcronym.hasPrefix(q.compact) || text.acronym.hasPrefix(q.compact) {
                return 650
            }
        }

        // 6. Substring match (for 3+ chars to avoid 2-letter mid-word noise like "ar" in every word).
        if q.compact.count >= 3 {
            if text.stripped.contains(q.stripped) || text.joined.contains(q.joined) {
                return 620 + compactnessBonus(queryLen: q.stripped.count, textLen: text.stripped.count)
            }
            if text.strippedCompact.contains(q.strippedCompact) || text.compact.contains(q.compact) {
                return 590 + compactnessBonus(queryLen: q.strippedCompact.count, textLen: text.strippedCompact.count)
            }
        }

        // 7. Typo-tolerant fuzzy match (bounded Damerau-Levenshtein with transpositions).
        return fuzzyScore(text, against: q)
    }

    private static func compactnessBonus(queryLen: Int, textLen: Int) -> Int {
        guard textLen > 0 else { return 0 }
        let ratio = min(1.0, Double(queryLen) / Double(textLen))
        return Int((ratio * 40).rounded())
    }

    private static func matchesWordPrefixesInOrder(_ queryWords: [String], in targetWords: [String]) -> Bool {
        var idx = 0
        for qw in queryWords {
            var matched = false
            while idx < targetWords.count {
                let tw = targetWords[idx]
                idx += 1
                if tw.hasPrefix(qw) {
                    matched = true
                    break
                }
            }
            if !matched { return false }
        }
        return !queryWords.isEmpty
    }

    private static func matchesWordPrefixesUnordered(_ queryWords: [String], in targetWords: [String]) -> Bool {
        guard queryWords.count <= targetWords.count else { return false }
        var used = Array(repeating: false, count: targetWords.count)
        for qw in queryWords {
            var matched = false
            for (i, tw) in targetWords.enumerated() where !used[i] && tw.hasPrefix(qw) {
                used[i] = true
                matched = true
                break
            }
            if !matched { return false }
        }
        return true
    }

    private static func fuzzyScore(_ text: NormalizedText, against q: NormalizedText) -> Int {
        // Single-token typo against compact title ("spiedrman" → "Spider-Man", "shawsank" → "Shawshank").
        if q.words.count == 1 {
            let qw = q.compact
            let budget = editBudget(for: qw.count)
            guard budget > 0 else { return 0 }
            var bestDist = Int.max
            for tw in text.words {
                let d = tokenEditDistance(qw, target: tw, maxDist: budget)
                if d < bestDist { bestDist = d }
                if bestDist == 1 { break }
            }
            if bestDist > 1 {
                for compactTarget in [text.strippedCompact, text.compact] where compactTarget.count >= qw.count - budget {
                    let prefixLen = min(compactTarget.count, qw.count + budget)
                    let prefix = String(compactTarget.prefix(prefixLen))
                    let d = tokenEditDistance(qw, target: prefix, maxDist: budget)
                    if d < bestDist { bestDist = d }
                }
            }
            guard bestDist <= budget else { return 0 }
            return max(360, 540 - bestDist * 65 + compactnessBonus(queryLen: qw.count, textLen: text.strippedCompact.count))
        }

        // Multi-word query: every word must match (exact/prefix, or within edit budget).
        // Require at least one substantial word to avoid matching random multi-word sentences.
        guard q.words.count <= 6 else { return 0 }
        var totalEdits = 0
        var used = Array(repeating: false, count: text.words.count)
        for qw in q.words {
            let budget = editBudget(for: qw.count)
            var bestIdx: Int?
            var bestDist = Int.max
            for (i, tw) in text.words.enumerated() where !used[i] {
                if tw.hasPrefix(qw) {
                    bestIdx = i
                    bestDist = 0
                    break
                }
                if budget > 0 {
                    let d = tokenEditDistance(qw, target: tw, maxDist: min(budget, bestDist - 1))
                    if d < bestDist {
                        bestDist = d
                        bestIdx = i
                    }
                }
            }
            guard let chosen = bestIdx, bestDist <= budget else { return 0 }
            used[chosen] = true
            totalEdits += bestDist
            if totalEdits > 3 { return 0 }
        }
        return max(350, 530 - totalEdits * 60)
    }

    private static func editBudget(for length: Int) -> Int {
        switch length {
        case ..<4: 0
        case 4...6: 1
        default: 2
        }
    }

    /// Optimal string alignment (Damerau-Levenshtein) distance between `query`
    /// and `target` (or `target`'s prefix of comparable length for partial-word typos).
    static func tokenEditDistance(_ query: String, target: String, maxDist: Int) -> Int {
        guard maxDist > 0 else { return query == target ? 0 : Int.max }
        let a = Array(query.utf8)
        let bFull = Array(target.utf8)
        guard !a.isEmpty, !bFull.isEmpty else { return Int.max }
        // Guard against 4-char noise when even the first two characters don't overlap.
        if a.count <= 4, a[0] != bFull[0] {
            let isLeadingSwap = a.count >= 2 && bFull.count >= 2 && a[0] == bFull[1] && a[1] == bFull[0]
            if !isLeadingSwap { return Int.max }
        }

        // Check full word first, then prefix of length a.count (and a.count + 1 for deletions like "shawsank" → "shawshank").
        var best = Int.max
        if abs(a.count - bFull.count) <= maxDist {
            best = min(best, osaDistance(a, bFull, maxDist: maxDist))
        }
        if best > 1, bFull.count > a.count {
            let p1 = Array(bFull.prefix(a.count))
            best = min(best, osaDistance(a, p1, maxDist: min(maxDist, best - 1)))
            if best > 1, bFull.count >= a.count + 1 {
                let p2 = Array(bFull.prefix(a.count + 1))
                best = min(best, osaDistance(a, p2, maxDist: min(maxDist, best - 1)))
            }
        }
        return best
    }

    private static func osaDistance(_ a: [UInt8], _ b: [UInt8], maxDist: Int) -> Int {
        let m = a.count
        let n = b.count
        if abs(m - n) > maxDist { return Int.max }
        var prev2 = Array(repeating: 0, count: n + 1)
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            var rowMin = i
            let ai = a[i - 1]
            for j in 1...n {
                let cost = ai == b[j - 1] ? 0 : 1
                var v = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, ai == b[j - 2], a[i - 2] == b[j - 1] {
                    v = min(v, prev2[j - 2] + 1)
                }
                curr[j] = v
                if v < rowMin { rowMin = v }
            }
            if rowMin > maxDist { return Int.max }
            swap(&prev2, &prev)
            swap(&prev, &curr)
        }
        return prev[n] <= maxDist ? prev[n] : Int.max
    }
}

/// Immutable, pre-normalized in-memory snapshot of the user's library catalog.
/// Queries run synchronously in < 1 ms on Apple Silicon with zero network waits.
public struct SearchCatalog: Sendable {
    public let entries: [SearchMatcher.Entry]
    public let genres: [String]
    public let updatedAt: Date?

    public static let empty = SearchCatalog(items: [], updatedAt: nil)

    public init(items: [BaseItem], updatedAt: Date? = .now) {
        var seen: Set<String> = []
        var unique: [SearchMatcher.Entry] = []
        var genreSet: Set<String> = []
        unique.reserveCapacity(items.count)
        for item in items where seen.insert(item.id).inserted {
            unique.append(SearchMatcher.Entry(item))
            for g in item.genres ?? [] where !g.isEmpty { genreSet.insert(g) }
        }
        self.entries = unique
        self.genres = genreSet.sorted()
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// Matches `term` against the indexed catalog, best-first within each kind
    /// (capped at `limitPerKind` per kind).
    public func search(_ term: String, limitPerKind: Int = 24) -> [BaseItem] {
        let q = SearchMatcher.NormalizedText(term)
        guard !q.isEmpty, !entries.isEmpty else { return [] }

        var scored: [(entry: SearchMatcher.Entry, score: Int)] = []
        for entry in entries {
            let s = SearchMatcher.score(entry, against: q)
            if s > 0 { scored.append((entry, s)) }
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.entry.primary.stripped.count != b.entry.primary.stripped.count {
                return a.entry.primary.stripped.count < b.entry.primary.stripped.count
            }
            return a.entry.sortKey < b.entry.sortKey
        }

        var counts: [ItemKind: Int] = [:]
        var out: [BaseItem] = []
        for (entry, _) in scored {
            let n = counts[entry.item.kind, default: 0]
            guard n < limitPerKind else { continue }
            counts[entry.item.kind] = n + 1
            out.append(entry.item)
        }
        return out
    }

    /// Evaluates a `CollectionFilter` locally against the catalog (0 ms) so
    /// understood smart-search rows render immediately without another server hop.
    public func filter(_ filter: CollectionFilter, limit: Int = 40, now: Date = .now, playedNow: [String: Bool] = [:], favoriteNow: [String: Bool] = [:]) -> [BaseItem] {
        guard !entries.isEmpty else { return [] }
        let allowedKinds = Set(filter.base.includeItemTypes)
        let genreAliases: Set<String> = {
            guard let g = filter.genre else { return [] }
            let lower = g.lowercased()
            var names: Set<String> = [lower]
            for list in SearchIntent.genreNames.values where list.contains(where: { $0.lowercased() == lower }) {
                for alias in list { names.insert(alias.lowercased()) }
            }
            return names
        }()
        let queryNorm = filter.searchTerm.map(SearchMatcher.NormalizedText.init)

        var matched: [SearchMatcher.Entry] = []
        for entry in entries {
            let item = entry.item
            if let parentId = filter.base.parentId, item.parentId != parentId { continue }
            if !allowedKinds.isEmpty, !allowedKinds.contains(item.kind) { continue }

            let isPlayed = playedNow[item.id] ?? item.isPlayed
            let isFavorite = favoriteNow[item.id] ?? item.isFavorite
            if filter.watched == .unwatched, isPlayed { continue }
            if filter.watched == .watched, !isPlayed { continue }
            if filter.favourites, !isFavorite { continue }

            if !genreAliases.isEmpty, entry.genresLower.isDisjoint(with: genreAliases) { continue }
            if let decade = filter.decade {
                guard let y = item.productionYear, (decade..<(decade + 10)).contains(y) else { continue }
            }
            if let minRating = filter.minRating {
                guard (item.communityRating ?? 0) >= minRating else { continue }
            }
            if let queryNorm, !queryNorm.isEmpty, SearchMatcher.score(entry, against: queryNorm) == 0 { continue }
            if !filter.matches(item, now: now) { continue }
            matched.append(entry)
        }

        let effectiveSort: CollectionFilter.Sort = filter.added != .any ? .added : filter.sort
        switch effectiveSort {
        case .name:
            matched.sort { $0.sortKey < $1.sortKey }
        case .added:
            matched.sort { ($0.item.dateCreated ?? $0.item.premiereDate ?? .distantPast) > ($1.item.dateCreated ?? $1.item.premiereDate ?? .distantPast) }
        case .released:
            matched.sort { ($0.item.productionYear ?? 0, $0.item.premiereDate ?? .distantPast) > ($1.item.productionYear ?? 0, $1.item.premiereDate ?? .distantPast) }
        case .rating:
            matched.sort { ($0.item.communityRating ?? 0, $0.sortKey) > ($1.item.communityRating ?? 0, $1.sortKey) }
        }
        return Array(matched.prefix(limit).map(\.item))
    }
}

/// Manages the persistent on-device search catalog for the active account.
///
/// - `snapshot` is readable synchronously from any thread (`Mutex`-backed) so
///   typing in Search produces results on every keystroke with 0 ms delay.
/// - Hydrates immediately from `ContentCache` on disk, then refreshes quietly
///   in paged sequential requests (never overwhelming Jellyfin).
/// - Merges locally downloaded items so offline search works seamlessly.
public actor SearchIndex {
    private struct Persisted: Codable, Sendable {
        let items: [BaseItem]
        let updatedAt: Date
    }

    private let cache: ContentCache
    private let state = Mutex<SearchCatalog>(.empty)
    private var accountId: String?
    private var lastRefresh: ContinuousClock.Instant?
    private var inFlight: Task<Void, Never>?
    private var downloadedItems: [BaseItem] = []
    private var serverItems: [BaseItem] = []

    /// Maximum items pulled per library group so extreme libraries stay bounded in RAM.
    public static let pageSize = 1000
    public static let maxItems = 15_000
    /// Minimum time between automatic background refreshes.
    public static let freshWindow: Duration = .seconds(300)

    public init(cache: ContentCache = .shared) {
        self.cache = cache
    }

    /// Synchronous read of the latest pre-indexed catalog snapshot (0 ms).
    public nonisolated var snapshot: SearchCatalog {
        state.withLock { $0 }
    }

    /// Hydrates from disk cache for `accountId` (instant) and clears stale state
    /// if the account changed.
    public func attach(accountId: String?, downloads: [BaseItem] = []) async {
        if self.accountId != accountId {
            inFlight?.cancel()
            inFlight = nil
            self.accountId = accountId
            self.lastRefresh = nil
            self.serverItems = []
            self.downloadedItems = downloads
            publish(updatedAt: nil)
            if let accountId, let cached = await cache.value(Persisted.self, for: cacheKey(accountId)) {
                self.serverItems = cached.items
                publish(updatedAt: cached.updatedAt)
                TraceFile.write("search", "index hydrated from cache: \(cached.items.count) items")
            }
        } else {
            self.downloadedItems = downloads
            publish(updatedAt: snapshot.updatedAt)
        }
    }

    /// Updates offline/downloaded items merged into the local index.
    public func updateDownloads(_ items: [BaseItem]) {
        downloadedItems = items
        publish(updatedAt: snapshot.updatedAt)
    }

    /// Ensures the catalog index is loaded and reasonably fresh. Coalesces
    /// concurrent calls; respects `freshWindow` unless `force == true`.
    public func refresh(client: JellyfinClient, accountId: String, libraries: [BaseItem] = [], downloads: [BaseItem] = [], force: Bool = false) async {
        await attach(accountId: accountId, downloads: downloads)
        if !force, let lastRefresh, ContinuousClock.now - lastRefresh < Self.freshWindow, !serverItems.isEmpty {
            return
        }
        if let existing = inFlight {
            await existing.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await MetadataTraffic.asBackground {
                await self.fetchAll(client: client, accountId: accountId, libraries: libraries)
            }
        }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Direct injection for tests or pre-loaded views.
    public func seed(_ items: [BaseItem], updatedAt: Date = .now) {
        serverItems = items
        lastRefresh = .now
        publish(updatedAt: updatedAt)
    }

    public func clear() {
        inFlight?.cancel()
        inFlight = nil
        accountId = nil
        lastRefresh = nil
        serverItems = []
        downloadedItems = []
        state.withLock { $0 = .empty }
    }

    private func fetchAll(client: JellyfinClient, accountId: String, libraries: [BaseItem]) async {
        let start = ContinuousClock.now
        var collected: [BaseItem] = []

        // 1. Core video/collection libraries (sequential paging — avoids Jellyfin concurrent search quirk).
        let coreKinds: [ItemKind] = [.movie, .series, .boxSet, .playlist, .video]
        var startIndex = 0
        while collected.count < Self.maxItems, !Task.isCancelled {
            guard let page = try? await client.catalogIndexPage(includeItemTypes: coreKinds, startIndex: startIndex, limit: Self.pageSize) else {
                break
            }
            collected.append(contentsOf: page.items)
            if page.items.count < Self.pageSize { break }
            startIndex += page.items.count
        }

        // 2. Music (artists + albums) if the server has a music library (or when libraries aren't known yet).
        let musicLibraries = libraries.filter { $0.collectionType == "music" }
        if !Task.isCancelled {
            if !musicLibraries.isEmpty {
                for lib in musicLibraries where !Task.isCancelled {
                    if let artists = try? await client.albumArtists(parentId: lib.id, limit: Self.pageSize).items {
                        collected.append(contentsOf: artists)
                    }
                    if let albums = try? await client.catalogIndexPage(includeItemTypes: [.musicAlbum], parentId: lib.id, limit: Self.pageSize).items {
                        collected.append(contentsOf: albums)
                    }
                }
            } else if libraries.isEmpty {
                if let artists = try? await client.albumArtists(parentId: nil, limit: Self.pageSize).items {
                    collected.append(contentsOf: artists)
                }
                if let albums = try? await client.catalogIndexPage(includeItemTypes: [.musicAlbum], limit: Self.pageSize).items {
                    collected.append(contentsOf: albums)
                }
            }
        }

        // 3. Audiobooks, if the server has a books library.
        for lib in libraries where lib.collectionType == "books" && !Task.isCancelled {
            if let books = try? await client.catalogIndexPage(includeItemTypes: [.audioBook], parentId: lib.id, limit: Self.pageSize).items {
                collected.append(contentsOf: books)
            }
        }

        guard !Task.isCancelled, self.accountId == accountId else { return }
        guard !collected.isEmpty || serverItems.isEmpty else { return }

        let now = Date.now
        serverItems = collected
        lastRefresh = .now
        publish(updatedAt: now)
        await cache.store(Persisted(items: collected, updatedAt: now), for: cacheKey(accountId))
        let elapsed = (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))
        TraceFile.write("search", "index refreshed: \(collected.count) items in \(elapsed)")
    }

    private func publish(updatedAt: Date?) {
        // Server items first (fresher metadata), then downloaded items as offline fallback.
        let catalog = SearchCatalog(items: serverItems + downloadedItems, updatedAt: updatedAt)
        state.withLock { $0 = catalog }
    }

    private func cacheKey(_ accountId: String) -> String { "search-index-v1-\(accountId)" }
}

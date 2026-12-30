import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import Observation
import SwiftUI
import os

nonisolated struct BrowseSection: Identifiable, Codable, Sendable, Equatable {
    enum Style: String, Codable, Sendable { case poster, landscape, square }
    var id: String
    var title: String
    var items: [BaseItem]
    var style: Style
    var seeAll: ItemQuery?
    /// The line of copy under the title.
    var subtitle: String? = nil
    /// Everything behind "View all" (when known).
    var total: Int? = nil
    /// The library it's drawn from ("Movies") — the collection page's sentence starts with it.
    var library: String? = nil
    /// How "View all" narrows `seeAll`, so it opens a page of its own rather
    /// than the whole library re-sorted ("added in the last month",
    /// "rated 7.5+", "from the 2020s").
    var added: CollectionFilter.Added = .any
    var minRating: Double? = nil
    var decade: Int? = nil
    /// New Episodes / New Shows / New Movies: each card's reason for being
    /// here, and the page "View all" opens.
    var arrivals: [Arrival]? = nil
    var arrivalsSpec: ArrivalsSpec? = nil
    /// A Playlists row: the library "View all" opens.
    var playlistsLibrary: BaseItem? = nil
    /// A row that fills itself as it comes into view (see `Shelves`).
    var source: Shelves.Source? = nil
    /// A collection's row: its page is what "View all" opens.
    var collection: BaseItem? = nil
    /// The kind of line written under the title once the row's filled.
    var line: RowLine.Kind? = nil
    /// A music row: the page of albums or artists "View all" opens.
    var musicGrid: MusicGrid? = nil

    /// What "View all" opens: the narrowed query, or (a row with no query
    /// behind it, like Next Up) the whole row it was cut from.
    var seeAllSpec: GridSpec {
        guard let seeAll else { return GridSpec(title: title, items: items, library: library ?? title) }
        var filter = CollectionFilter(base: seeAll, libraryName: library ?? title)
        filter.added = added
        filter.minRating = minRating
        filter.decade = decade
        return GridSpec(title: title, filter: filter)
    }

    static func == (a: Self, b: Self) -> Bool {
        guard a.id == b.id, a.title == b.title, a.subtitle == b.subtitle, a.total == b.total,
              a.items.count == b.items.count else { return false }
        return zip(a.items, b.items).allSatisfy { x, y in
            x.id == y.id
                && x.userData?.played == y.userData?.played
                && x.userData?.isFavorite == y.userData?.isFavorite
                && x.userData?.playbackPositionTicks == y.userData?.playbackPositionTicks
        }
    }
}

@MainActor
@Observable
final class HomeModel {
    enum UnreachableReason: Equatable {
        /// Session token expired or was revoked (HTTP 401).
        case unauthorized
        /// macOS/iOS actively reported Local Network permission denied.
        case localNetworkDenied
        /// Local server IP/host unreachable (commonly away from home Wi-Fi or server offline).
        case localServerUnreachable(host: String)
        /// Remote server address unreachable.
        case serverUnreachable(host: String, detail: String)
    }

    private(set) var sections: [BrowseSection] = []
    private(set) var unreachable: UnreachableReason?
    private(set) var loadedOnce = false
    /// Set when Phase 1 rendered playable Continue Watching / Next Up rows but
    /// `/UserViews` failed, so Home reloads Phase 2 as soon as `app.libraries`
    /// recovers on a subsequent `MainTabView` retry.
    private(set) var needsSecondaryLoad = false
    /// Everything after the first rows: genres, collections, because you
    /// watched… (each loads as it comes into view).
    let shelves = LazyShelves()
    private struct LoadRequest {
        var session: UserSession
        var usage: [String: Double]
        var hidden: Set<String>
        var continueWatching: ContinueWatchingFilter
        var playedNow: [String: Bool]
        var clearedResume: Set<String>
        var collections: BaseItem?
        var knownViews: [BaseItem]
        var catalog: SearchCatalog?
        var loadViews: (() async throws -> [BaseItem])?
        var onFailover: (() async -> Bool)?
        var retriedAfterLocalPermission: Bool = false
    }

    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var pendingLoad: LoadRequest?
    @ObservationIgnored private var latestPlayedNow: [String: Bool] = [:]
    @ObservationIgnored private var latestClearedResume: Set<String> = []
    @ObservationIgnored private var latestContinueWatching: ContinueWatchingFilter = .init()

    func load(_ session: UserSession, usage: [String: Double] = [:], hidden: Set<String> = [], continueWatching: ContinueWatchingFilter = .init(),
              playedNow: [String: Bool] = [:], clearedResume: Set<String> = [],
              collections: BaseItem? = nil, knownViews: [BaseItem] = [], catalog: SearchCatalog? = nil,
              loadViews: (() async throws -> [BaseItem])? = nil,
              onFailover: (() async -> Bool)? = nil) async {
        let request = LoadRequest(
            session: session, usage: usage, hidden: hidden, continueWatching: continueWatching,
            playedNow: playedNow, clearedResume: clearedResume, collections: collections,
            knownViews: knownViews, catalog: catalog, loadViews: loadViews, onFailover: onFailover
        )
        if isLoading {
            pendingLoad = request
            return
        }
        isLoading = true
        defer { isLoading = false }
        var current: LoadRequest? = request
        while let req = current, !Task.isCancelled {
            pendingLoad = nil
            await performLoad(req)
            current = pendingLoad
        }
    }

    /// Reconciles Continue Watching and Next Up synchronously (0 ms) after
    /// Mark Watched, Remove from Continue Watching, or Start Over Next Time.
    func applyLocalOverrides(playedNow: [String: Bool], clearedResume: Set<String>, continueWatching: ContinueWatchingFilter) {
        latestPlayedNow = playedNow
        latestClearedResume = clearedResume
        latestContinueWatching = continueWatching
        var updated: [BrowseSection] = []
        for var section in sections {
            switch section.id {
            case "resume":
                section.items = continueWatching.apply(section.items).filter {
                    !(playedNow[$0.id] ?? $0.isPlayed) && !clearedResume.contains($0.id)
                }
                section.total = section.items.count
                if !section.items.isEmpty { updated.append(section) }
            case "nextup":
                section.items = section.items.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
                section.total = section.items.count
                if !section.items.isEmpty { updated.append(section) }
            default:
                updated.append(section)
            }
        }
        if updated != sections { sections = updated }
    }

    private func performLoad(_ req: LoadRequest) async {
        let session = req.session
        let usage = req.usage
        let hidden = req.hidden
        let continueWatching = req.continueWatching
        let playedNow = req.playedNow
        let clearedResume = req.clearedResume
        let collections = req.collections
        let knownViews = req.knownViews
        let catalog = req.catalog
        let loadViews = req.loadViews
        let onFailover = req.onFailover

        latestPlayedNow = playedNow
        latestClearedResume = clearedResume
        latestContinueWatching = continueWatching
        let key = "home-\(session.id)"
        shelves.cacheKey = "home-lines-\(session.id)"
        if sections.isEmpty, let cached = await ContentCache.shared.value([BrowseSection].self, for: key), !cached.isEmpty {
            BlurHashCache.shared.prewarm(cached.flatMap(\.items))
            sections = cached
            applyLocalOverrides(playedNow: playedNow, clearedResume: clearedResume, continueWatching: continueWatching)
            LaunchClock.markFirstContent()
        }
        await shelves.restore()

        // When on a local LAN address with a remote alternate available, fail
        // fast (3 s instead of 15 s) so away-from-home blackholed LAN packets
        // fail over to the remote URL within seconds.
        let phase1Timeout: TimeInterval? = (session.server.url.isOnLocalNetwork && session.server.allURLs.count > 1) ? 3.0 : nil
        let client = session.client

        // Start `/UserViews` concurrently ONLY when `knownViews` is empty,
        // without blocking Phase 1 (`Continue Watching` & `Next Up`) on it.
        // On busy SQLite-backed Jellyfin servers `/UserViews` can take >15 s
        // while `resume` and `nextUp` return in ~150 ms.
        let viewsTask: Task<Result<[BaseItem], any Error>, Never>? = knownViews.isEmpty ? Task {
            do {
                if let loadViews { return .success(try await loadViews()) }
                return .success(try await client.userViews(timeout: phase1Timeout ?? 30.0).items)
            } catch {
                return .failure(error)
            }
        } : nil
        defer { viewsTask?.cancel() }

        do {
            // Phase 1 (critical path — 1 RTT): Continue Watching & Next Up ONLY.
            // Never wait on `/UserViews` before rendering playable Home content,
            // and never swallow errors with `try?` so 401 or transport failures
            // always trigger failover or recovery UI.
            let actNow: [BrowseSection] = try await Perf.measure("home.load", .homeLoad) {
                async let resumeResult: Result<[BaseItem], any Error> = {
                    do { return .success(try await client.resumeItems(limit: 24, timeout: phase1Timeout).items) }
                    catch { return .failure(error) }
                }()
                async let nextUpResult: Result<[BaseItem], any Error> = {
                    do { return .success(try await client.nextUp(limit: 24, timeout: phase1Timeout).items) }
                    catch { return .failure(error) }
                }()

                let rRes = await resumeResult
                let nRes = await nextUpResult

                if Task.isCancelled { throw CancellationError() }
                for res in [rRes, nRes] {
                    if case .failure(let err) = res {
                        if err is CancellationError { throw CancellationError() }
                        if case .unauthorized = err as? JellyfinError { throw err }
                    }
                }
                // Both Phase 1 endpoints failed: surface the transport error
                // immediately so `catch` fails over or shows recovery UI.
                if case .failure(let firstError) = rRes,
                   case .failure = nRes {
                    throw firstError
                }

                var rows: [BrowseSection] = []
                let resumeRaw = (try? rRes.get()) ?? []
                let resumeItems = continueWatching.apply(resumeRaw).filter {
                    !(playedNow[$0.id] ?? $0.isPlayed) && !clearedResume.contains($0.id)
                }
                if !resumeItems.isEmpty {
                    rows.append(BrowseSection(id: "resume", title: "Continue Watching", items: resumeItems, style: .poster, total: resumeItems.count))
                }
                let nextRaw = (try? nRes.get()) ?? []
                let nextItems = nextRaw.filter { !(playedNow[$0.id] ?? $0.isPlayed) }
                if !nextItems.isEmpty {
                    rows.append(BrowseSection(id: "nextup", title: "Next Up", items: nextItems, style: .poster, total: nextItems.count))
                }
                return rows
            }
            guard !Task.isCancelled else { return }
            if !actNow.isEmpty {
                BlurHashCache.shared.prewarm(actNow.flatMap(\.items))
                LaunchClock.markFirstContent()
            }
            // Render Phase 1 immediately (even while `/UserViews` is still in flight),
            // preserving any cached Discover rows below Continue Watching / Next Up.
            let merged = actNow + sections.filter { !$0.isActNow }
            if merged != sections { sections = merged }
            applyLocalOverrides(playedNow: latestPlayedNow, clearedResume: latestClearedResume, continueWatching: latestContinueWatching)
            unreachable = nil

            // Resolve library views for Phase 2 (Arrivals, Playlists, Discover).
            let allViews: [BaseItem]
            if !knownViews.isEmpty {
                allViews = knownViews
            } else if let viewsTask {
                switch await viewsTask.value {
                case .success(let views):
                    allViews = views
                case .failure(let err):
                    if err is CancellationError || Task.isCancelled { throw CancellationError() }
                    if case .unauthorized = err as? JellyfinError { throw err }
                    // Phase 1 already rendered playable Home content (or cache is
                    // on screen): keep Home usable instead of replacing it with
                    // an error wall just because `/UserViews` was slow/timed out.
                    if !sections.isEmpty {
                        needsSecondaryLoad = true
                        loadedOnce = true
                        return
                    }
                    throw err
                }
            } else {
                allViews = []
            }
            guard !Task.isCancelled else { return }
            needsSecondaryLoad = false

            // Phase 2 (background — never throttles visible posters): Arrivals,
            // Playlists, Top Shelf, and Discover shelves.
            let secondary = await MetadataTraffic.asBackground {
                await Self.fetchSecondary(client, views: allViews, usage: usage, hidden: hidden)
            }
            guard !Task.isCancelled else { return }
            let fresh = actNow + secondary
            BlurHashCache.shared.prewarm(secondary.flatMap(\.items))
            if !fresh.isEmpty || sections.isEmpty || allViews.isEmpty {
                if fresh != sections { sections = fresh }
                applyLocalOverrides(playedNow: latestPlayedNow, clearedResume: latestClearedResume, continueWatching: latestContinueWatching)
                if !fresh.isEmpty {
                    await ContentCache.shared.store(fresh, for: key)
                }
            }
            LaunchClock.markFirstContent()
            loadedOnce = true
            if !sections.isEmpty || allViews.isEmpty {
                TopShelfWriter.update(sections, client: client, usage: usage, views: allViews)
            }
            let libraries = allViews.filter { ($0.collectionType == "movies" || $0.collectionType == "tvshows") && !hidden.contains($0.id) }
            let nextShelves = await Shelves.home(libraries: libraries, collections: collections, client: client, catalog: catalog)
            guard !Task.isCancelled else { return }
            shelves.replace(nextShelves)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if case .unauthorized = error as? JellyfinError {
                sections = []
                shelves.replace([])
                unreachable = .unauthorized
                loadedOnce = true
                return
            }
            if case .transport = error as? JellyfinError,
               let onFailover, await onFailover() {
                // Switched to another reachable address (e.g. local → remote); the
                // new session will reload Home cleanly without showing an error wall.
                return
            }
            if sections.isEmpty {
                shelves.replace([])
                let host = session.server.url.host() ?? session.server.url.absoluteString
                #if !os(tvOS)
                if case .transport = error as? JellyfinError, LocalNetworkAccess.isLocal(session.server.url) {
                    let permission = await LocalNetworkAccess.checkPermission()
                    guard !Task.isCancelled else { return }
                    if permission == .granted, !req.retriedAfterLocalPermission {
                        // User may have just tapped Allow on the macOS/iOS Local
                        // Network prompt during the 1.2 s probe; retry once immediately.
                        var retry = req
                        retry.retriedAfterLocalPermission = true
                        await performLoad(retry)
                        return
                    }
                    unreachable = permission == .denied ? .localNetworkDenied : .localServerUnreachable(host: host)
                } else {
                    unreachable = .serverUnreachable(host: host, detail: error.localizedDescription)
                }
                #else
                if case .transport = error as? JellyfinError, LocalNetworkAccess.isLocal(session.server.url) {
                    unreachable = .localServerUnreachable(host: host)
                } else {
                    unreachable = .serverUnreachable(host: host, detail: error.localizedDescription)
                }
                #endif
            }
            loadedOnce = true
        }
    }

    /// Secondary Home sections (New Episodes, New Shows, New Movies, Playlists),
    /// sharing one Series query per TV library and fetching playlists in parallel.
    nonisolated static func fetchSecondary(_ client: JellyfinClient, views: [BaseItem], usage: [String: Double] = [:],
                                           hidden: Set<String> = []) async -> [BrowseSection] {
        let libraries = LibraryOrder.ordered(views, scores: usage)
            .filter { ($0.collectionType == "movies" || $0.collectionType == "tvshows") && !hidden.contains($0.id) }
        let playlistLibraries = views.filter { $0.collectionType == "playlists" && !hidden.contains($0.id) }

        async let arrivalsSections: [BrowseSection] = withTaskGroup(of: (Int, [BrowseSection]).self) { group in
            for (i, lib) in libraries.enumerated() {
                group.addTask {
                    let sameKind = libraries.filter { $0.collectionType == lib.collectionType }.count > 1
                    let suffix = sameKind ? " · \(lib.name ?? "")" : ""
                    if lib.collectionType == "tvshows" {
                        let (episodes, shows) = await Arrivals.fetchTV(library: lib.id, client: client, limit: 20)
                        var out: [BrowseSection] = []
                        if !episodes.isEmpty {
                            let title = ArrivalKind.episodes.title + suffix
                            var s = BrowseSection(id: "latest-episodes-\(lib.id)", title: title, items: episodes.map(\.card), style: .landscape, library: lib.name)
                            s.arrivals = episodes
                            s.arrivalsSpec = ArrivalsSpec(kind: .episodes, libraryId: lib.id, title: title)
                            out.append(s)
                        }
                        if !shows.isEmpty {
                            let title = ArrivalKind.shows.title + suffix
                            var s = BrowseSection(id: "latest-tvshows-\(lib.id)", title: title, items: shows.map(\.card), style: .landscape, library: lib.name)
                            s.arrivals = shows
                            s.arrivalsSpec = ArrivalsSpec(kind: .shows, libraryId: lib.id, title: title)
                            out.append(s)
                        }
                        return (i, out)
                    } else {
                        let movies = (try? await Arrivals.fetch(.movies, library: lib.id, client: client, limit: 20)) ?? []
                        guard !movies.isEmpty else { return (i, []) }
                        let title = ArrivalKind.movies.title + suffix
                        var s = BrowseSection(id: "latest-movies-\(lib.id)", title: title, items: movies.map(\.card), style: .landscape, library: lib.name)
                        s.arrivals = movies
                        s.arrivalsSpec = ArrivalsSpec(kind: .movies, libraryId: lib.id, title: title)
                        return (i, [s])
                    }
                }
            }
            var out: [(Int, [BrowseSection])] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }

        async let playlistSections: [BrowseSection] = withTaskGroup(of: (Int, BrowseSection?).self) { group in
            for (i, lib) in playlistLibraries.enumerated() {
                group.addTask {
                    let list = (try? await Playlists.list(library: lib.id, client: client)) ?? []
                    guard !list.isEmpty else { return (i, nil) }
                    var s = BrowseSection(id: "playlists-\(lib.id)", title: lib.name ?? "Playlists", items: list, style: .landscape, total: list.count, library: lib.name)
                    s.subtitle = Playlists.lede(list)
                    s.playlistsLibrary = lib
                    return (i, s)
                }
            }
            var out: [(Int, BrowseSection?)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }

        return await arrivalsSections + playlistSections
    }

    /// All home rows in parallel: total latency ≈ the slowest single request.
    nonisolated static func fetch(_ client: JellyfinClient, usage: [String: Double] = [:], hidden: Set<String> = [],
                                  continueWatching: ContinueWatchingFilter = .init()) async throws -> [BrowseSection] {
        async let resumeRes: Result<[BaseItem], any Error> = {
            do { return .success(try await client.resumeItems(limit: 24).items) }
            catch { return .failure(error) }
        }()
        async let nextUpRes: Result<[BaseItem], any Error> = {
            do { return .success(try await client.nextUp(limit: 24).items) }
            catch { return .failure(error) }
        }()
        let views = try await client.userViews().items
        async let secondary = fetchSecondary(client, views: views, usage: usage, hidden: hidden)

        let r = await resumeRes
        let n = await nextUpRes
        for res in [r, n] {
            if case .failure(let err) = res {
                if err is CancellationError { throw CancellationError() }
                if case .unauthorized = err as? JellyfinError { throw err }
            }
        }
        var sections: [BrowseSection] = []
        let resumeItems = continueWatching.apply((try? r.get()) ?? [])
        if !resumeItems.isEmpty { sections.append(BrowseSection(id: "resume", title: "Continue Watching", items: resumeItems, style: .poster, total: resumeItems.count)) }
        let nextItems = (try? n.get()) ?? []
        if !nextItems.isEmpty { sections.append(BrowseSection(id: "nextup", title: "Next Up", items: nextItems, style: .poster, total: nextItems.count)) }
        sections += await secondary
        return sections
    }
}

/// Tracks which item has focus *without* invalidating the screen that owns
/// it. Each card keeps a local @FocusState and reports here; only views that
/// read `featured` (hero header, backdrop) re-render. Debounced so flicking
/// across a row doesn't churn through backdrops.
@MainActor
@Observable
final class FocusTracker {
    private(set) var featured: BaseItem?
    /// The row with focus — immediate, not debounced (the shelf list moves
    /// it to the top as soon as focus enters it).
    private(set) var row: String?
    /// Called once focus has *rested* on a card (~350 ms): the user is
    /// probably about to open or play it, so start fetching now.
    @ObservationIgnored var onDwell: ((BaseItem) -> Void)?
    /// Every page's featured item, app-wide (the companion app shows it).
    static var onFeatured: ((BaseItem) -> Void)?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func focused(_ item: BaseItem, row: String? = nil) {
        HitchMonitor.shared.noteActivity()
        if let row, row != self.row { self.row = row }
        // At once: the page's words and its colour wash follow focus in the
        // same frame (the wash costs nothing; a backdrop was why this waited).
        if featured?.id != item.id { featured = item }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Pace.of(.milliseconds(160)))
            guard !Task.isCancelled else { return }
            FocusTracker.onFeatured?(item)
            try? await Task.sleep(for: Pace.of(.milliseconds(190)))
            guard !Task.isCancelled else { return }
            self?.onDwell?(item)
        }
    }

}

extension EnvironmentValues {
    @Entry var focusTracker: FocusTracker?
}

private struct ReportsFocus: ViewModifier {
    let item: BaseItem
    var row: String?
    @Environment(\.focusTracker) private var tracker
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, now in if now { tracker?.focused(item, row: row) } }
    }
}

extension View {
    func reportsFocus(_ item: BaseItem, row: String? = nil) -> some View { modifier(ReportsFocus(item: item, row: row)) }
    /// Runs `action` whenever this view gains focus.
    func onFocused(_ action: @escaping () -> Void) -> some View { modifier(OnFocused(action: action)) }
}

private struct OnFocused: ViewModifier {
    let action: () -> Void
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, now in if now { action() } }
    }
}

/// Home: a few rows of what you'd act on now (your queue, Continue
/// Watching, Next Up), then Discover — everything else, a line each, opening
/// that set as a grid. Built from the primitives only (see `Page`).
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.openURL) private var openURL
    @State private var model = HomeModel()
    @State private var tracker = FocusTracker()
    @FocusState private var firstFocused: Bool
    @State private var addingAddress = false
    @State private var addressInput = ""
    @State private var addressError: String?
    @State private var savingAddress = false

    var body: some View {
        let page = EditorialHome(sections: model.sections, userName: app.session?.account.userName)
        let rows = page.sections.filter(\.isActNow)
        let discover = page.sections.filter { !$0.isActNow } + model.shelves.sections
        let queueLeads = !app.queue.isEmpty
        Page(nil) {
            if queueLeads {
                QueueSection(store: app.queue, firstCardFocus: $firstFocused)
            }
            ForEach(rows) { section in
                ShelfSection(section: section, firstCardFocus: !queueLeads && section.id == rows.first?.id ? $firstFocused : nil)
                    .equatable()
            }
            if model.sections.isEmpty && !model.loadedOnce {
                // Rows to come, at their size: nothing moves when they arrive.
                PageSection(nil) { WaitingCards(.poster, count: 8, row: true) }
                if discover.isEmpty {
                    PageSection("Discover") { WaitingLines(6, posters: true) }
                }
            }
            if !discover.isEmpty {
                PageSection("Discover", identifier: "home.discover") {
                    LineList(discover) { section in
                        DiscoverLine(section: section) { id in near(id) }
                            .modifier(FirstFocus(binding: !queueLeads && rows.isEmpty && section.id == discover.first?.id ? $firstFocused : nil))
                    }
                }
            }
            status
        }
        .environment(\.focusTracker, tracker)
        .task {
            tracker.onDwell = { [app] item in Self.prefetch(item, app: app) }
            await reload()
            app.queue.candidates = model.sections.first { $0.id == "nextup" }?.items ?? []
        }
        // Local mutations update Continue Watching and Next Up immediately (0 ms).
        .onChange(of: app.localStateChanges) { _, _ in
            model.applyLocalOverrides(playedNow: app.playedNow, clearedResume: app.clearedResume, continueWatching: app.continueWatchingFilter)
        }
        // Something marked watched or changed on the server: sync fresh rows.
        .onChange(of: app.contentChanges) { _, _ in Task { await reload() } }
        // Keep `app.homeNeedsRecovery` in sync immediately when Phase 1 clears
        // `unreachable` (don't wait for slow Phase 2 / Shelves to finish).
        .onChange(of: model.unreachable) { _, now in app.homeNeedsRecovery = now != nil }
        // If `MainTabView.loadLibraries()` recovers (e.g. after macOS/iOS Local
        // Network permission is granted, or after a slow `/UserViews` retry
        // succeeds following Phase 1), reload Home immediately so Discover &
        // Arrivals populate.
        .onChange(of: app.libraries.isEmpty) { wasEmpty, isEmpty in
            if wasEmpty && !isEmpty && (model.unreachable != nil || model.needsSecondaryLoad) { Task { await reload() } }
        }
        .claimsLaunchFocus($firstFocused, ready: !model.sections.isEmpty, key: "home")
        .alert("Add Server Address", isPresented: $addingAddress) {
            TextField("https://jellyfin.example.com", text: $addressInput)
                .textContentType(.URL)
                .onSubmit { submitAddress() }
            Button("Connect") { submitAddress() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a remote or updated address for \(app.session?.server.name ?? "your server"). \(Brand.displayName) keeps both your home and remote addresses and switches automatically.")
        }
        .alert("Couldn’t Connect", isPresented: Binding(get: { addressError != nil }, set: { if !$0 { addressError = nil } })) {
            Button("OK") { addressError = nil }
        } message: {
            Text(addressError ?? "")
        }
    }

    private func submitAddress() {
        let raw = addressInput
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !savingAddress else { return }
        savingAddress = true
        Task {
            defer { savingAddress = false }
            do {
                _ = try await app.addServerAddress(raw, makeActive: true)
                addressInput = ""
                await reload()
            } catch {
                addressError = error.localizedDescription
            }
        }
    }

    private func retryFromUser() {
        if app.libraries.isEmpty { app.contentChanged() }
        Task { await reload() }
    }

    private func reload() async {
        guard let session = app.session else { return }
        await model.load(session, usage: app.libraryUsage.scores, hidden: app.settings.hiddenLibraries,
                         continueWatching: app.continueWatchingFilter, playedNow: app.playedNow, clearedResume: app.clearedResume,
                         collections: app.collectionLibraries.first, knownViews: app.libraries, catalog: app.searchIndex.snapshot,
                         loadViews: { [app] in try await app.fetchUserViews(for: session) }) {
            if case .switched = await app.resolveServerAddress() { return true }
            return false
        }
        app.homeNeedsRecovery = model.unreachable != nil
    }

    private func near(_ id: String) {
        guard let client = app.session?.client else { return }
        let catalog = app.searchIndex.snapshot
        let played = app.playedNow
        let favorites = app.favoriteNow
        Task { await model.shelves.near(id, client: client, catalog: catalog, playedNow: played, favoriteNow: favorites) }
    }

    @ViewBuilder private var status: some View {
        let serverName = app.session?.server.name ?? "your server"
        let hasDownloads = !app.downloadedSearchItems().isEmpty
        switch model.unreachable {
        case .unauthorized:
            EmptyState("Session Expired", symbol: "person.crop.circle.badge.exclamationmark",
                       message: "Your sign-in on \(serverName) is no longer valid. Sign in again to keep watching.") {
                Pill("Sign In Again", systemImage: "person.badge.key", prominent: true, alwaysShowsTitle: true) { app.signOut() }
                    .accessibilityIdentifier("home.signInAgain")
                if hasDownloads {
                    Pill("Downloads", systemImage: "arrow.down.circle", alwaysShowsTitle: true) { navigate(.downloads) }
                        .accessibilityIdentifier("home.downloads")
                }
            }
        case .localNetworkDenied:
            EmptyState("Can’t Reach Your Server", symbol: "wifi.exclamationmark",
                       message: "\(Brand.displayName) needs Local Network access to reach \(serverName) on your home network — or add a remote address to connect over the internet.") {
                if let url = LocalNetworkAccess.settingsURL { Pill("Open Settings", systemImage: "gear", prominent: true, alwaysShowsTitle: true) { openURL(url) } }
                Pill("Add Remote Address", systemImage: "globe", alwaysShowsTitle: true) { addressInput = ""; addingAddress = true }
                    .accessibilityIdentifier("home.addAddress")
                Pill("Try Again", systemImage: "arrow.clockwise", alwaysShowsTitle: true) { retryFromUser() }
                if hasDownloads {
                    Pill("Downloads", systemImage: "arrow.down.circle", alwaysShowsTitle: true) { navigate(.downloads) }
                        .accessibilityIdentifier("home.downloads")
                }
            }
        case .localServerUnreachable(let host):
            EmptyState("Can’t Reach Your Server", symbol: "wifi.exclamationmark",
                       message: "Couldn’t reach \(serverName) at \(host). If you’re away from home, add its remote address — \(Brand.displayName) will switch between home and remote automatically.") {
                Pill("Add Remote Address", systemImage: "globe", prominent: true, alwaysShowsTitle: true) { addressInput = ""; addingAddress = true }
                    .accessibilityIdentifier("home.addAddress")
                Pill("Try Again", systemImage: "arrow.clockwise", alwaysShowsTitle: true) { retryFromUser() }
                if hasDownloads {
                    Pill("Downloads", systemImage: "arrow.down.circle", alwaysShowsTitle: true) { navigate(.downloads) }
                        .accessibilityIdentifier("home.downloads")
                }
                if let url = LocalNetworkAccess.settingsURL {
                    Pill("Local Network Settings", systemImage: "gear", alwaysShowsTitle: true) { openURL(url) }
                }
            }
        case .serverUnreachable(let host, let detail):
            EmptyState("Can’t Reach Your Server", symbol: "wifi.exclamationmark",
                       message: "Couldn’t reach \(serverName) at \(host). \(detail)") {
                Pill("Try Again", systemImage: "arrow.clockwise", prominent: true, alwaysShowsTitle: true) { retryFromUser() }
                Pill("Change Address", systemImage: "globe", alwaysShowsTitle: true) { addressInput = ""; addingAddress = true }
                    .accessibilityIdentifier("home.addAddress")
                if hasDownloads {
                    Pill("Downloads", systemImage: "arrow.down.circle", alwaysShowsTitle: true) { navigate(.downloads) }
                        .accessibilityIdentifier("home.downloads")
                }
            }
        case nil:
            if model.sections.isEmpty && model.loadedOnce {
                EmptyState("Your Libraries Are Empty", symbol: "film.stack", message: "Add films, shows or music to your server and they’ll be here.")
            }
        }
    }
}

/// Home's words: the fetched sections, retitled and described by `Editorial`.
struct EditorialHome {
    let copy: Editorial
    let sections: [BrowseSection]

    init(sections raw: [BrowseSection], userName: String?, now: Date = .now) {
        func items(_ prefix: String) -> [BaseItem] { raw.filter { $0.id.hasPrefix(prefix) }.flatMap(\.items) }
        let copy = Editorial(now: now, userName: userName, inProgress: items("resume"), nextUp: items("nextup"),
                             recentMovies: items("latest-movies"), recentShows: items("latest-tvshows"))
        self.copy = copy
        sections = raw.map { section in
            var s = section
            let words: Editorial.Copy
            switch section.id {
            // Plain names, no line under them: what these rows are needs no copy.
            case "resume", "nextup": words = Editorial.Copy(title: section.title, subtitle: nil)
            case let id where id.hasPrefix("playlists-"): words = Editorial.Copy(title: section.title, subtitle: section.subtitle)
            default:
                if let arrivals = section.arrivals, let spec = section.arrivalsSpec {
                    words = Editorial.Copy(title: section.title, subtitle: Arrivals.lede(spec.kind, arrivals, now: now))
                } else {
                    words = copy.recent(section.items, library: section.title)
                }
            }
            s.title = words.title
            s.subtitle = words.subtitle
            return s
        }
    }
}

extension HomeView {
    /// Shared by Home and Library: details + artwork for what's focused, and a
    /// PlaybackInfo prewarm for playable cards (Continue Watching / Next Up),
    /// so a single click starts playback with the round trip already done.
    static func prefetch(_ item: BaseItem, app: AppModel) {
        guard let client = app.session?.client else { return }
        DetailPrefetcher.shared.prefetch(item, client: client)
        if item.kind.isPlayable { app.prewarm(item) }
    }
}

/// The app opens on content, not the tab bar (like the TV app). The first
/// page only, once per launch: pages after it open as focus moves along the
/// tab bar, and one claiming focus pulled it out of the tabs (and never
/// yank focus back after the user has moved). Retries because the card may
/// not be in the focus tree on the first frame after data arrives.
struct LaunchFocusClaim: ViewModifier {
    let binding: FocusState<Bool>.Binding
    let ready: Bool
    let key: String
    @MainActor static var claimed = false
    @MainActor static func reset() { claimed = false }

    func body(content: Content) -> some View {
        content
            .onAppear { TraceFile.write("focus", "page \(key) appeared") }
            .task(id: ready) {
                guard ready, !Self.claimed else { return }
                Self.claimed = true
                TraceFile.write("focus", "page \(key) claims launch focus")
                for _ in 0..<20 where !binding.wrappedValue {
                    binding.wrappedValue = true
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
    }
}

extension View {
    /// Scrolling counts as interaction for frame timing (the TV's focus moves
    /// already do; a touch screen or trackpad scrolls without them).
    func notesScrollActivity() -> some View {
        onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in HitchMonitor.shared.noteActivity() }
    }

    func claimsLaunchFocus(_ binding: FocusState<Bool>.Binding, ready: Bool, key: String) -> some View {
        modifier(LaunchFocusClaim(binding: binding, ready: ready, key: key))
    }
}


extension BaseItem {
    /// Select plays it (resuming): a specific episode, or anything already
    /// started. Everything else opens its page. Hold for the rest.
    var playsOnSelect: Bool { kind.isPlayable && (kind == .episode || resumePosition != nil) }
}

extension AppModel {
    /// What Select on a card does, everywhere.
    func select(_ item: BaseItem, navigate: NavigateAction) {
        if audiobooks[item.id] != nil { navigate(.audiobook(item.id)); return }
        switch item.kind {
        case .musicAlbum, .musicArtist, .audio: openMusic(item, navigate: navigate)
        case .audioBook: navigate(.audiobook(item.id))
        case .person: navigate(.person(Person(id: item.id, name: item.name, primaryImageTag: item.imageTags?["Primary"])))
        default: if item.playsOnSelect { play(item) } else { navigate(.item(item)) }
        }
    }

    /// An album's page, an artist's, or (a song) its album's.
    func openMusic(_ item: BaseItem, navigate: NavigateAction) {
        switch item.kind {
        case .musicArtist: navigate(.artist(item))
        case .audio:
            guard let id = item.albumId else { playMusic([item], from: item.name); return }
            var album = BaseItem(id: id, name: item.album, kind: .musicAlbum)
            album.albumArtist = item.albumArtist
            if let tag = item.albumPrimaryImageTag { album.imageTags = ["Primary": tag] }
            navigate(.album(album))
        default: navigate(.album(item))
        }
    }
}

/// Hold Select on a card. Details comes first, so hold-then-click opens the
/// page of something whose Select plays it.
struct ItemContextMenu: View {
    let item: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button(item.kind == .episode ? "Episode Details" : "See Details", systemImage: "info.circle") { navigate(.item(item)) }
        if item.kind.isPlayable {
            Button("Play", systemImage: "play.fill") { app.play(item) }
            if app.hasResume(item) {
                Button("Start Over", systemImage: "gobackward") { app.play(item, resume: false) }
                Button("Start Over Next Time", systemImage: "arrow.counterclockwise") { app.startOverNextTime(item) }
                Button("Remove from Continue Watching", systemImage: "minus.circle") { app.removeFromContinueWatching(item) }
            }
            Button(app.queue.contains(item.id) ? "Remove from Queue" : "Add to Queue",
                   systemImage: app.queue.contains(item.id) ? "text.badge.checkmark" : "text.badge.plus") { app.toggleQueue(item) }
        }
        let played = app.isPlayed(item)
        Button(played ? "Mark Unwatched" : "Mark Watched", systemImage: played ? "eye.slash" : "eye") {
            app.setPlayed(item, !played)
        }
        let favorite = app.isFavorite(item)
        Button(favorite ? "Remove Favorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
            app.setFavorite(item, !favorite)
        }
    }
}

/// Frame timing for the benches (the hitch monitor's scores, to the log).
@MainActor
enum Benchmark {
    /// The frame summary to the trace (the Mac's container can't be read
    /// from outside; `-traceStderr` carries this out).
    static func traceFrames(_ what: String) {
        guard let f = Metrics.shared.summary(.frameTime) else { TraceFile.write("benchmark", "\(what): no frames scored"); return }
        func ms(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
        TraceFile.write("benchmark", "\(what): \(f.count) frames, p50 \(ms(f.p50)) ms, p95 \(ms(f.p95)) ms, max \(ms(f.max)) ms")
    }

}

// MARK: - Navigation plumbing

/// Push a route onto the app's NavigationStack from anywhere below it.
struct NavigateAction {
    let push: (Route) -> Void
    func callAsFunction(_ route: Route) { push(route) }
}

extension EnvironmentValues {
    @Entry var navigate = NavigateAction { _ in }
}

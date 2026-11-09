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
    /// One row that scrolls sideways (Continue Watching, Next Up), not a grid
    /// of two rows with "View all".
    var scrolls = false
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

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.items.map(\.id) == b.items.map(\.id) }
}

@MainActor
@Observable
final class HomeModel {
    private(set) var sections: [BrowseSection] = []
    private(set) var error: String?
    /// The server is on this network and couldn't be reached: most likely
    /// Local Network access is off for the app (the Mac never asked).
    private(set) var localNetworkBlocked = false
    private(set) var loadedOnce = false
    /// Everything after the first rows: genres, collections, because you
    /// watched… (each loads as it comes into view).
    let shelves = LazyShelves()

    func load(_ session: UserSession, usage: [String: Double] = [:], hidden: Set<String> = [], continueWatching: ContinueWatchingFilter = .init(),
              collections: BaseItem? = nil) async {
        let key = "home-\(session.id)"
        if sections.isEmpty, let cached = await ContentCache.shared.value([BrowseSection].self, for: key), !cached.isEmpty {
            BlurHashCache.shared.prewarm(cached.flatMap(\.items))
            sections = cached
            LaunchClock.markFirstContent()
        }
        do {
            let fresh = try await Perf.measure("home.load", .homeLoad) { try await Self.fetch(session.client, usage: usage, hidden: hidden, continueWatching: continueWatching) }
            BlurHashCache.shared.prewarm(fresh.flatMap(\.items))
            if fresh != sections { sections = fresh }
            TopShelfWriter.update(fresh, client: session.client, usage: usage)
            error = nil
            localNetworkBlocked = false
            LaunchClock.markFirstContent()
            await ContentCache.shared.store(fresh, for: key)
            let libraries = ((try? await session.client.userViews().items) ?? [])
                .filter { ($0.collectionType == "movies" || $0.collectionType == "tvshows") && !hidden.contains($0.id) }
            shelves.replace(await Shelves.home(libraries: libraries, collections: collections, client: session.client))
        } catch {
            if sections.isEmpty { self.error = error.localizedDescription }
            if case .transport = error as? JellyfinError, !Platform.isTV, LocalNetworkAccess.isLocal(session.server.url) { localNetworkBlocked = true }
        }
        loadedOnce = true
    }

    /// All home rows in parallel: total latency ≈ the slowest single request.
    nonisolated static func fetch(_ client: JellyfinClient, usage: [String: Double] = [:], hidden: Set<String> = [],
                                  continueWatching: ContinueWatchingFilter = .init()) async throws -> [BrowseSection] {
        // More than a row shows: the rest is behind "View all".
        async let resume = client.resumeItems(limit: 50)
        async let nextUp = client.nextUp(limit: 50)
        async let views = client.userViews()

        // What's new comes from the libraries you show; Continue Watching
        // and Next Up from all of them.
        let libraries = LibraryOrder.ordered(try await views.items, scores: usage)
            .filter { ($0.collectionType == "movies" || $0.collectionType == "tvshows") && !hidden.contains($0.id) }
        // What's new, by what it is: New Episodes and New Shows from each
        // shows library, New Movies from each films one. With two libraries
        // of a kind, the row says which ("New Shows · Anime").
        let rows: [(lib: BaseItem, kind: ArrivalKind)] = libraries.flatMap { lib in
            lib.collectionType == "tvshows" ? [(lib, ArrivalKind.episodes), (lib, .shows)] : [(lib, .movies)]
        }
        let latest = try await withThrowingTaskGroup(of: (Int, BrowseSection).self) { group in
            for (i, row) in rows.enumerated() {
                group.addTask {
                    let arrivals = (try? await Arrivals.fetch(row.kind, library: row.lib.id, client: client, limit: 20)) ?? []
                    let sameKind = libraries.filter { $0.collectionType == row.lib.collectionType }.count > 1
                    let title = row.kind.title + (sameKind ? " · \(row.lib.name ?? "")" : "")
                    let id = "latest-\(row.kind == .movies ? "movies" : row.kind == .shows ? "tvshows" : "episodes")-\(row.lib.id)"
                    var s = BrowseSection(id: id, title: title, items: arrivals.map(\.card), style: .landscape, scrolls: true, library: row.lib.name)
                    s.arrivals = arrivals
                    s.arrivalsSpec = ArrivalsSpec(kind: row.kind, libraryId: row.lib.id, title: title)
                    return (i, s)
                }
            }
            var out: [(Int, BrowseSection)] = []
            for try await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }

        var sections: [BrowseSection] = []
        // Not played lately, or removed: Settings → Keep in Continue Watching.
        let resumeItems = continueWatching.apply((try? await resume.items) ?? [])
        if !resumeItems.isEmpty { sections.append(BrowseSection(id: "resume", title: "Continue Watching", items: resumeItems,
                                                                       style: BrowseCard.continueWatchingShape == .poster ? .poster : .landscape, scrolls: true, total: resumeItems.count)) }
        let nextItems = (try? await nextUp.items) ?? []
        // The shows' posters, big: what's next is a show, not an episode's name.
        if !nextItems.isEmpty { sections.append(BrowseSection(id: "nextup", title: "Next Up", items: nextItems, style: .poster, scrolls: true, total: nextItems.count)) }
        sections += latest.filter { !$0.items.isEmpty }
        // Playlists (video ones: music doesn't play here), after what's new.
        for lib in (try await views.items).filter({ $0.collectionType == "playlists" && !hidden.contains($0.id) }) {
            let list = (try? await Playlists.list(library: lib.id, client: client)) ?? []
            guard !list.isEmpty else { continue }
            var s = BrowseSection(id: "playlists-\(lib.id)", title: lib.name ?? "Playlists", items: list, style: .landscape, scrolls: true, total: list.count, library: lib.name)
            s.subtitle = Playlists.lede(list)
            s.playlistsLibrary = lib
            sections.append(s)
        }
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

    func seed(_ item: BaseItem?) {
        if featured == nil { featured = item }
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

/// Hero + backdrop bound to the tracker: the only views that re-render on focus moves.
private struct BackgroundOnly: View {
    @Environment(\.theme) private var theme
    var body: some View { theme.backgroundGradient.ignoresSafeArea() }
}

struct TrackedBackdrop: View {
    let tracker: FocusTracker
    /// `-perfNoBackdrop`: the theme background only (device measurements).
    private static let off = ProcessInfo.processInfo.arguments.contains("-perfNoBackdrop")
    var body: some View {
        // A wash of the focused item's colours, not its backdrop: no image
        // decoded and faded in at every focus move (the detail page has it).
        if Self.off { BackgroundOnly() } else { ColorWash(tracker.featured) }
    }
}

struct TrackedHero: View {
    let tracker: FocusTracker
    var body: some View { HeroInfo(item: tracker.featured) }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var model = HomeModel()
    @State private var tracker = FocusTracker()
    @FocusState private var firstCardFocused: Bool

    var body: some View {
        let page = EditorialHome(sections: model.sections, userName: app.session?.account.userName, queue: app.queue.plan.entries.map(\.item))
        // The pick's Play takes launch focus when there's a pick; the first card otherwise.
        let pickLeads = !BrowseCard.opensOnFocus && !page.picks.isEmpty      // the TV: no hero, the first row's open tile is it
        ZStack(alignment: .top) {
            TrackedBackdrop(tracker: tracker)
            CollectionList(sections: page.sections + model.shelves.sections, firstCardFocus: pickLeads ? nil : $firstCardFocused, onNear: { id in
                guard let client = app.session?.client else { return }
                Task { await model.shelves.near(id, client: client) }
            }, showsQueue: true) {
                if !BrowseCard.opensOnFocus { HomePickSection(picks: page.picks, playFocus: pickLeads ? $firstCardFocused : nil)
                    .padding(.top, Space.s) }
            }
            if model.localNetworkBlocked {
                ContentUnavailableView {
                    Label("Can’t Reach Your Server", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("\(Brand.displayName) needs Local Network access to reach \(app.session?.server.name ?? "your server"). Turn it on in \(Platform.isMac ? "System Settings → Privacy & Security → Local Network" : "Settings → Privacy & Security → Local Network"), then try again.")
                } actions: {
                    if let url = LocalNetworkAccess.settingsURL {
                        Pill("Open Settings", systemImage: "gearshape", prominent: true, alwaysShowsTitle: true) { openURL(url) }
                    }
                    Pill("Try Again", systemImage: "arrow.clockwise", alwaysShowsTitle: true) { Task { if let s = app.session { await model.load(s, usage: app.libraryUsage.scores, hidden: app.settings.hiddenLibraries, continueWatching: app.continueWatchingFilter, collections: app.collectionLibraries.first) } } }
                }
            } else if let error = model.error {
                ContentUnavailableView("Can’t Reach Your Server", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if model.sections.isEmpty && model.loadedOnce {
                ContentUnavailableView("Your Libraries Are Empty", systemImage: "film.stack")
            }
        }
        .environment(\.focusTracker, tracker)
        .task {
            tracker.onDwell = { [app] item in Self.prefetch(item, app: app) }
            if let session = app.session { await model.load(session, usage: app.libraryUsage.scores, hidden: app.settings.hiddenLibraries, continueWatching: app.continueWatchingFilter, collections: app.collectionLibraries.first) }
            app.queue.candidates = model.sections.first { $0.id == "nextup" }?.items ?? []
            tracker.seed(EditorialHome.picks(model.sections, queue: app.queue.plan.entries.map(\.item)).first?.item ?? model.sections.first?.items.first)
        }
        // Something marked watched: Continue Watching and Next Up move on.
        .onChange(of: app.contentChanges) { _, _ in
            Task { if let session = app.session { await model.load(session, usage: app.libraryUsage.scores, hidden: app.settings.hiddenLibraries, continueWatching: app.continueWatchingFilter, collections: app.collectionLibraries.first) } }
        }
        .claimsLaunchFocus($firstCardFocused, ready: !model.sections.isEmpty, key: "home")
        .hidesNavigationBar()
    }
}

/// Home's words: the fetched sections, retitled and described by `Editorial`,
/// and the pick that leads the page (`HomePicks`).
struct EditorialHome {
    let copy: Editorial
    let sections: [BrowseSection]
    let picks: [HomePicks.Pick]

    init(sections raw: [BrowseSection], userName: String?, queue: [BaseItem] = [], now: Date = .now) {
        func items(_ prefix: String) -> [BaseItem] { raw.filter { $0.id.hasPrefix(prefix) }.flatMap(\.items) }
        let copy = Editorial(now: now, userName: userName, inProgress: items("resume"), nextUp: items("nextup"),
                             recentMovies: items("latest-movies"), recentShows: items("latest-tvshows"))
        self.copy = copy
        picks = Self.picks(raw, queue: queue, now: now)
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

extension EditorialHome {
    /// From the rows Home already loaded: no requests of its own.
    static func picks(_ raw: [BrowseSection], queue: [BaseItem], now: Date = .now) -> [HomePicks.Pick] {
        func items(_ prefix: String) -> [BaseItem] { raw.filter { $0.id.hasPrefix(prefix) }.flatMap(\.items) }
        return HomePicks.make(now: now, queue: queue, inProgress: items("resume"), nextUp: items("nextup"))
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
private struct LaunchFocusClaim: ViewModifier {
    let binding: FocusState<Bool>.Binding
    let ready: Bool
    let key: String
    @MainActor static var claimed = false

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


/// The focused title's logo. Moving between titles, the logo's box resizes
/// to the new one's shape while the two crossfade, each drawn at its own
/// size — and the old one stays until the new one has loaded, so there's no
/// empty frame and no image drawn in the wrong box (the old flicker).
struct HeroLogo: View {
    let item: BaseItem
    /// The most room it gets (it shrinks to the logo's shape inside).
    var box: CGSize = Self.box
    @Environment(\.jellyfin) private var client
    @Environment(\.displayScale) private var scale
    @State private var shown: (key: String, image: CGImage)?
    static let box = CGSize(width: 520, height: 150)

    /// The TV's box, scaled for nearer screens.
    static func box(for device: DesignSystem.Layout.Device) -> CGSize {
        switch device {
        case .tv: box
        case .mac, .pad: CGSize(width: 340, height: 100)
        case .phone: CGSize(width: 240, height: 72)
        }
    }

    private var request: ImageRequest? {
        guard let client, let source = ArtworkSource.resolve(item, .logo) else { return nil }
        return source.request(client: client, pixelWidth: Int(box.width * scale))
    }

    /// The logo fitted into the box (the box shrinks to it).
    private func fitted(_ image: CGImage) -> CGSize {
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let width = min(box.width, box.height * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    var body: some View {
        let size = shown.map { fitted($0.image) } ?? box
        ZStack(alignment: .bottomLeading) {
            if let shown {
                Image(decorative: shown.image, scale: scale)
                    .resizable()
                    .scaledToFit()
                    .id(shown.key)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .bottomLeading)
        .frame(width: box.width, height: box.height, alignment: .bottomLeading)
        .task(id: request?.key) {
            guard let request, shown?.key != request.key else { return }
            var image = ImagePipeline.shared.cachedImage(for: request)
            if image == nil { image = try? await ImagePipeline.shared.image(for: request) }
            guard let image, !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.35)) { shown = (request.key, image) }
        }
    }
}

/// Logo/title + metadata + overview for the focused item.
struct HeroInfo: View {
    let item: BaseItem?
    @Environment(\.theme) private var theme
    @Environment(\.hideSpoilers) private var hideSpoilers

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Spacer(minLength: 0)
            if let item {
                if ArtworkSource.resolve(item, .logo) != nil {
                    HeroLogo(item: item)
                } else {
                    Text(item.kind == .episode ? item.seriesName ?? "" : item.name ?? "")
                        .font(.pageTitle)
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(2)
                }
                MetadataLine(item: item)
                if let overview = item.overview {
                    Text(overview)
                        .font(.detailText)
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(3)
                        .spoilerBlur(item.spoils(hidingSpoilers: hideSpoilers))
                        .frame(maxWidth: Size.readable, alignment: .leading)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: item?.id)
        .padding(.bottom, Space.l)       // breathing room above the first row
    }
}

struct MetadataLine: View {
    let item: BaseItem
    @Environment(\.theme) private var theme

    var body: some View {
        let parts = Self.parts(for: item)
        Text(parts.joined(separator: "  ·  "))
            .font(.metadataText)
            .foregroundStyle(theme.secondaryText)
            .lineLimit(1)
    }

    static func parts(for item: BaseItem) -> [String] {
        var parts: [String] = []
        if item.kind == .episode {
            parts.append([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · "))
        }
        if let year = item.productionYear { parts.append(String(year)) }
        if let rating = item.officialRating { parts.append(rating) }
        if let runtime = item.runtime { parts.append(runtimeString(runtime)) }
        if let score = item.communityRating { parts.append("★ " + score.formatted(.number.precision(.fractionLength(1)))) }
        if let genres = item.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.filter { !$0.isEmpty }
    }

    static func runtimeString(_ d: Duration) -> String {
        let minutes = Int(d.components.seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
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
        switch item.kind {
        case .musicAlbum, .musicArtist, .audio: openMusic(item, navigate: navigate)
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
            if item.resumePosition != nil {
                Button("Start Over", systemImage: "gobackward") { app.play(item, resume: false) }
                Button("Start Over Next Time", systemImage: "arrow.counterclockwise") { app.startOverNextTime(item) }
                Button("Remove from Continue Watching", systemImage: "minus.circle") { app.removeFromContinueWatching(item) }
            }
            Button(app.queue.contains(item.id) ? "Remove from Queue" : "Add to Queue",
                   systemImage: app.queue.contains(item.id) ? "text.badge.checkmark" : "text.badge.plus") { app.toggleQueue(item) }
        }
        let played = app.playedNow[item.id] ?? item.isPlayed
        Button(played ? "Mark Unwatched" : "Mark Watched", systemImage: played ? "eye.slash" : "eye") {
            app.setPlayed(item, !played)
        }
        Button(item.isFavorite ? "Remove Favorite" : "Favorite", systemImage: item.isFavorite ? "heart.slash" : "heart") {
            guard let client = app.session?.client else { return }
            Task { try? await client.setFavorite(!item.isFavorite, itemId: item.id) }
        }
    }
}

/// `-benchmark`: animate through every shelf, down and back up, once,
/// with the hitch monitor scoring every frame. Results go to the log (and
/// the HUD) so `scripts/benchmark.sh` can collect them.
@MainActor
enum Benchmark {
    /// The frame summary to the trace (the Mac's container can't be read
    /// from outside; `-traceStderr` carries this out).
    static func traceFrames(_ what: String) {
        guard let f = Metrics.shared.summary(.frameTime) else { TraceFile.write("benchmark", "\(what): no frames scored"); return }
        func ms(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
        TraceFile.write("benchmark", "\(what): \(f.count) frames, p50 \(ms(f.p50)) ms, p95 \(ms(f.p95)) ms, max \(ms(f.max)) ms")
    }

    static func scroll(through ids: [String], select: (String) -> Void) async {
        try? await Task.sleep(for: .milliseconds(500))  // let launch settle
        Metrics.shared.reset()
        HitchMonitor.shared.start()
        HitchMonitor.shared.resetTotals()
        Perf.logger("benchmark").info("benchmark start: \(ids.count, privacy: .public) shelves, monitor running \(HitchMonitor.shared.isRunning, privacy: .public)")
        for _ in 0..<1 {                                 // one pass: < 10 s total
            for id in ids + ids.reversed() {
                HitchMonitor.shared.noteActivity()
                Perf.logger("benchmark").info("scroll → \(id, privacy: .public)")
                select(id)
                try? await Task.sleep(for: .milliseconds(600))
                // The view's task restarts when rows reload; a cancelled run
                // must not report (it would race through with no sleeps).
                if Task.isCancelled { return }
            }
        }
        Perf.logger("benchmark").info("benchmark end: \(Metrics.shared.summary(.frameTime)?.count ?? 0, privacy: .public) frames scored")
        Self.traceFrames("scroll")
        let json = Metrics.shared.snapshotJSON()
        // To a file: os_log truncates messages past ~1 KB, and the snapshot
        // is bigger than that. scripts/benchmark.sh reads it from the container.
        let url = PerfRecorder.shared.latestURL.deletingLastPathComponent().appending(path: "benchmark.json")
        try? Data(json.utf8).write(to: url, options: .atomic)
        Perf.logger("benchmark").info("BENCHMARK written \(url.path, privacy: .public)")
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

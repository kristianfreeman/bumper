import AppCore
import DesignSystem
import Darwin
import Foundation
import Instrumentation
import JellyfinAPI
public import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS) || os(tvOS)
import UIKit
#endif

/// Public entry point used by the app target.
public struct AppRoot: View {
    @State private var app = AppModel()
    let cast: CastLink?
    let castPanel: AnyView?

    /// `cast`, `castPanel`: the iPhone/iPad's link to an Apple TV, behind the
    /// TV button in the corner (finding it, then steering it).
    public init(cast: CastLink? = nil, castPanel: AnyView? = nil) {
        self.cast = cast
        self.castPanel = castPanel
    }

    public var body: some View {
        RootView()
            .environment(\.castLink, cast)
            .environment(\.castPanel, castPanel)
            .appEnvironment(app)
            .onOpenURL { app.open($0) }                     // the Top Shelf: bumper://play/<id>
            .onAppear { app.cast = cast; app.applyRemoteSetting() }   // Play while connected goes to the TV (the views read it from the environment)
            .onChange(of: app.settings.allowRemote) { _, _ in app.applyRemoteSetting() }
            #if os(macOS)
            .task { await ResizeBench.run() }
            #endif
    }

    /// Call from the App's init, as early as possible.
    public static func markProcessStart() {
        LaunchClock.start = .now
        // Kernel exec → here: dyld, static initializers, and paging in the
        // binary and its frameworks.
        if let exec = processStartDate() {
            let ms = Date().timeIntervalSince(exec) * 1000
            Metrics.shared.record(.launchPreMain, value: ms)
            Perf.event("launch.preMain", "\(Int(ms)) ms")
        }
    }

    private static func processStartDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }
}

extension View {
    /// What every screen reads from around it: the app, its settings and
    /// theme, the server. (In-process view tests set the same around a page.)
    func appEnvironment(_ app: AppModel) -> some View {
        environment(app)
            .environment(app.settings)
            .environment(app.themes)
            .environment(\.theme, app.themes.theme)
            .environment(\.jellyfin, app.session?.client)
            .environment(\.hideSpoilers, app.settings.hideSpoilers)
            .environment(\.playedNow, app.playedNow)
            .environment(\.clearedResume, app.clearedResume)
            .environment(\.downloadStore, app.downloads)
            .preferredColorScheme(app.themes.theme.colorScheme)
            .tint(app.themes.theme.accent)
            // Every link the app opens goes through `openURL` (a trailer
            // online, Settings): with stand-ins (tests) none leaves the app.
            .transformEnvironment(\.openURL) { open in
                guard let standIns = app.standIns else { return }
                open = OpenURLAction { url in
                    standIns.openLink(url)
                    return .handled
                }
            }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        ZStack {
            theme.backgroundGradient.ignoresSafeArea()
            if let session = app.session {
                MainTabView(session: session, initialTab: app.options.route == "search" ? "search" : nil)
                    .id("\(session.id)|\(session.server.url.absoluteString)")
                    .fullScreen(isPresented: $app.showsAudiobook) {
                        if let player = app.audiobook {
                            AudiobookNowPlayingView(player: player)
                                .environment(app)
                                .environment(\.theme, theme)
                                .environment(\.jellyfin, app.session?.client)
                        }
                    }
                    .fullScreen(isPresented: $app.showsMusic) {
                        if let player = app.music {
                            MusicNowPlayingView(player: player)
                                .environment(app)
                                .environment(\.theme, theme)
                                .environment(\.jellyfin, app.session?.client)
                        }
                    }
            } else if let who = app.cloudSignIn {
                // Signed in on another of your devices: this one follows.
                VStack(spacing: Space.l) {
                    ProgressView()      // ui-lint: allow state — sign-in, not a page
                    Text("Signing in as \(who)…")
                        .font(.lineTitle)
                        .foregroundStyle(theme.primaryText)
                        .multilineTextAlignment(.center)
                    Text("From your other devices.")
                        .font(.detailText)
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                    Pill("Sign In Manually", systemImage: "person.badge.key", size: .small, alwaysShowsTitle: true) {
                        app.cancelCloudSignIn()
                    }
                    .padding(.top, Space.m)
                    .accessibilityIdentifier("onboarding.cloudSignIn.cancel")
                }
                .padding(.horizontal, Layout.horizontalMargin)
                .tvExitCommand { app.cancelCloudSignIn() }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("onboarding.cloudSignIn")
            } else {
                OnboardingView()
            }
        }
        .overlay(alignment: .topTrailing) {
            if app.showsPerformanceHUD {
                PerfHUD().padding(Space.xxxl).allowsHitTesting(false)
            }
        }
        .onAppear {
            PerfRecorder.shared.start()
            app.startCloudSignIn()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.enterForeground() }
            if phase == .background { app.enterBackground() }
            if phase != .active { PerfRecorder.shared.writeSession() }
        }
        #if os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            app.handleSystemWake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            app.handleWillTerminate()
        }
        #elseif os(iOS) || os(tvOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            app.handleWillTerminate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            app.handleMemoryWarning()
        }
        #endif
        .fullScreen(item: $app.playback) { request in
            PlayerView(request: request)
                .environment(app)
                .environment(\.theme, theme)
                .environment(\.jellyfin, app.session?.client)
        }
        .fullScreen(isPresented: $app.addingAccount) {
            OnboardingView(initialServer: app.session?.server) { app.addingAccount = false }
                .environment(app)
                .environment(\.theme, theme)
        }
    }
}

nonisolated enum Route: Hashable, Sendable {
    case item(BaseItem)
    case person(Person)
    case library(BaseItem)
    case grid(GridSpec)
    case arrivals(ArrivalsSpec)
    case settings(String)          // deep links / screenshots: "root", "subtitles", …
    case profile
    case audiobook(String)
    case album(BaseItem)
    case artist(BaseItem)
    case musicGrid(MusicGrid)
    case queue
    case downloads
    case downloadedShow(String)
}

nonisolated struct GridSpec: Hashable, Sendable {
    var title: String
    var filter: CollectionFilter
    /// A fixed list instead of a query (a Home row with no query behind it:
    /// Continue Watching, Next Up). No sentence to change.
    var items: [BaseItem]? = nil

    init(title: String, items: [BaseItem], library: String) {
        self.title = title
        self.items = items
        filter = CollectionFilter(base: ItemQuery(), libraryName: library)
    }

    // By what it shows, not every field of every item it carries (the
    // navigation path compares and hashes its pages on every change).
    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.filter == b.filter && a.items?.map(\.id) == b.items?.map(\.id)
    }

    func hash(into h: inout Hasher) {
        h.combine(title)
        h.combine(filter)
        h.combine(items?.map(\.id))
    }

    init(title: String, query: ItemQuery, library: String) {
        self.title = title
        filter = CollectionFilter(base: query, libraryName: library)
    }

    init(title: String, filter: CollectionFilter) {
        self.title = title
        self.filter = filter
    }
}

struct MainTabView: View {
    let session: UserSession
    @Environment(AppModel.self) private var app
    @Environment(\.castLink) private var cast
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    @State private var plan = SidebarPlan(views: [], maxTabs: MainTabView.libraryTabs, hasAudiobooks: { _ in false })
    @State private var libraryRetryTask: Task<Void, Never>?
    @State private var loadingLibraries = false
    /// Books libraries found to hold audiobooks (nil: not asked yet).
    @State private var audiobookLibraries: Set<String>?
    @State private var selection = "home"
    #if os(tvOS) || os(iOS)
    /// Your picture for the tab bar, round, drawn once it's loaded.
    @State private var profileIcon: UIImage?
    #endif
    #if os(macOS)
    /// The Mac: each place's pushed pages, and the places built so far.
    /// Pre-seed `"home"` so HomeView mounts on render 1 without an empty flash.
    @State private var paths: [String: [Route]] = [:]
    @State private var visited: Set<String> = ["home"]
    #endif

    init(session: UserSession, initialTab: String? = nil) {
        self.session = session
        let tab = initialTab ?? "home"
        _selection = State(initialValue: tab)
        var initialPlan = SidebarPlan(views: [], maxTabs: MainTabView.libraryTabs, hasAudiobooks: { _ in false })
        if Self.phone { initialPlan = initialPlan.foldedForPhone() }
        _plan = State(initialValue: initialPlan)
        #if os(macOS)
        _visited = State(initialValue: [tab])
        #endif
    }

    /// The places in the system's sidebar, the libraries grouped under
    /// Library, as the TV app has them: along the TV's left edge, on the iPad
    /// a bar on top that opens into the sidebar, the Mac's segmented control
    /// in the window toolbar. An iPhone has its tab bar at the bottom.
    var body: some View {
        #if os(macOS)
        macShell
        #elseif os(tvOS)
        // One stack around the tabs: a pushed page covers the whole screen,
        // tab bar and all, like the TV app's.
        RoutedStack(initial: app.launchRoute) { tabs.hidesNavigationBarEntirely() }
            .task { await loadLibraries() }
            .onChange(of: app.contentChanges) { _, _ in retryLibrariesIfNeeded() }
            .onChange(of: app.settings.hiddenLibraries) { _, _ in reapply() }
            .onDisappear { libraryRetryTask?.cancel(); libraryRetryTask = nil }
            .task(id: session.account.imageTag) { profileIcon = await ProfileIcon.make(session: session) }
            .task { await tabSwitchTest() }
        #else
        // A stack per tab (each keeps its own history, and the tab bar stays
        // as pages are pushed), with the TV's bar above the tabs.
        tabs
            .castBar(cast)
            .task { await loadLibraries() }
            .onChange(of: app.contentChanges) { _, _ in retryLibrariesIfNeeded() }
            .onDisappear { libraryRetryTask?.cancel(); libraryRetryTask = nil }
            .task(id: session.account.imageTag) { profileIcon = await ProfileIcon.make(session: session, size: ProfileIcon.tabSize) }
            .onChange(of: app.settings.hiddenLibraries) { _, _ in reapply() }
            // iPhone Duo folded or opened: the tabs for its new width.
            .onChange(of: compact) { _, _ in reapply() }
            .task { await tabSwitchTest() }
        #endif
    }

    /// Tests: `-tabSwitchTest` goes through every place twice, timing the
    /// frames (switching is what the places bar is for; it must be instant).
    private func tabSwitchTest() async {
        guard ProcessInfo.processInfo.arguments.contains("-tabSwitchTest") else { return }
        try? await Task.sleep(for: .seconds(3))
        Metrics.shared.reset()
        HitchMonitor.shared.start()
        HitchMonitor.shared.resetTotals()
        let ids = places.map(\.id).filter { $0 != "search" }
        // First visits build each page; after that a switch only shows one.
        for label in ["tabs, first visit", "tabs, switching back"] {
            var each: [String] = []
            for id in ids {
                Metrics.shared.reset()
                let start = ContinuousClock.now
                selection = id
                // The main thread is busy until the switch has been laid out
                // and committed: the time until it next runs anything else.
                await withCheckedContinuation { done in DispatchQueue.main.async { DispatchQueue.main.async { done.resume() } } }
                let busy = start.duration(to: .now).milliseconds
                for _ in 0..<6 { HitchMonitor.shared.noteActivity(); try? await Task.sleep(for: .milliseconds(100)) }
                each.append("\(id) \(Int(busy)) ms busy, frame \(Int(Metrics.shared.summary(.frameTime)?.max ?? 0)) ms")
            }
            TraceFile.write("benchmark", "\(label), worst frame: \(each.joined(separator: ", "))")
        }
    }

    /// An iPhone's tab bar holds five: Home, three libraries (the rest
    /// behind More) and Search. There, and on an iPad (whose floating bar
    /// shares the navigation bar's row), Downloads and Settings are in the
    /// profile menu instead.
    private static var phone: Bool { Layout.device == .phone }

    /// A compact width — an iPhone, iPhone Duo folded, an iPad in a narrow
    /// split — takes the iPhone's five-tab bar along the bottom; a regular
    /// one (an iPad, iPhone Duo open) the bar on top that opens into a
    /// sidebar, with every library it fits and More. By the space, not the
    /// device: the HIG's size classes, so an open Duo isn't a phone's five
    /// tabs stretched across a tablet's bar.
    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }
    private static var placesInMenu: Bool { Layout.device == .phone || Layout.device == .pad }
    static var libraryTabs: Int { libraryTabs(compact: phone) }
    static func libraryTabs(compact: Bool) -> Int { compact ? 3 : SidebarPlan.maxLibraryTabs }      // ui-lint: allow device — a count of tabs, not a size

    /// The places, in order (libraries most used first).
    private struct Place: Identifiable { let id: String; let title: String; let icon: String }

    private var places: [Place] {
        var out = [Place(id: "home", title: "Home", icon: "house")]
        for entry in plan.entries {
            switch entry {
            case .library(let view): out.append(Place(id: view.id, title: view.name ?? "Library", icon: icon(for: view)))
            case .audiobooks: out.append(Place(id: "audiobooks", title: "Audiobooks", icon: "headphones"))
            case .more: out.append(Place(id: "more", title: "More", icon: "square.grid.2x2"))
            }
        }
        if app.downloads != nil && !Self.placesInMenu { out.append(Place(id: "downloads", title: "Downloads", icon: "arrow.down.circle")) }
        out.append(Place(id: "search", title: "Search", icon: "magnifyingglass"))
        if !Self.placesInMenu { out.append(Place(id: "settings", title: "Settings", icon: "gearshape")) }
        return out
    }

    private func page(for id: String) -> some View {
        PlacePage(id: id, plan: plan).equatable()
    }

    #if os(macOS)
    /// The Mac: the places as a segmented control in the window toolbar,
    /// and the page filling the window. Every place visited stays built,
    /// shown or hidden, under one stack whose path is kept per place.
    private var macShell: some View {
        RoutedStack(path: Binding(get: { paths[selection] ?? [] }, set: { paths[selection] = $0 })) {
            ZStack {
                ForEach(places.filter { visited.contains($0.id) }) { place in
                    let shown = place.id == selection
                    page(for: place.id)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        .zIndex(shown ? 1 : 0)
                }
            }
        }
        // Outside the stack, so pushed pages keep them; once for the window
        // (per page, every switch rebuilt the toolbar).
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Go to", selection: $selection) {
                    // Words for every place: a segmented control mixing icon-only
                    // and text segments drew icons beside the wrong words.
                    ForEach(places) { place in Text(place.title).tag(place.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("places")
            }
        }
        .profileToolbar(app)
        // The player takes the window: the places bar would sit over the video.
        .toolbar(app.playback == nil && !app.showsAudiobook && !app.showsMusic ? .visible : .hidden, for: .windowToolbar)
        // The music playing, under every page (as in Music).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let player = app.music, app.playback == nil, !app.showsMusic { MiniPlayer(player: player) }
        }
        .frame(minWidth: 640, idealWidth: 1100, maxWidth: .infinity)
        .onAppear {
            visited.insert(selection)
            if paths.isEmpty { paths["home"] = app.launchRoute }
        }
        .onChange(of: selection) { left, tab in
            // The Mac's places work like the sidebar in Music or TV: going back
            // to one opens its top, not the page you'd gone into there.
            paths[left] = []
            visited.insert(tab)
            recordOpen(tab)
        }
        .onChange(of: app.pendingTab) { _, tab in
            guard let tab else { return }
            go(to: tab)
            app.pendingTab = nil
        }
        .task { await loadLibraries() }
        .onChange(of: app.contentChanges) { _, _ in retryLibrariesIfNeeded() }
        .onDisappear { libraryRetryTask?.cancel(); libraryRetryTask = nil }
        .onChange(of: app.settings.hiddenLibraries) { _, _ in reapply() }
        .task { await tabSwitchTest() }
    }
    #endif

    /// Asked to go to a place: its tab, or (one the iPhone keeps in the
    /// profile menu) its page.
    private func go(to tab: String) {
        if places.contains(where: { $0.id == tab }) {
            selection = tab
        } else if tab == "downloads" {
            app.pendingRoute = .downloads
        } else if tab == "settings" {
            app.pendingRoute = .settings("root")
        }
    }


    private func recordOpen(_ tab: String) {
        // Opening a library counts toward its place in the order.
        if tab == "audiobooks" {
            for lib in app.libraries where lib.collectionType == "books" { app.libraryUsage.record(lib.id, weight: LibraryUsage.openWeight) }
        } else if app.libraries.contains(where: { $0.id == tab }) {
            app.libraryUsage.record(tab, weight: LibraryUsage.openWeight)
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            // Every page through `page(for:)`: switching tabs re-renders this
            // view, and only an equatable page stops that reaching every page.
            Tab("Home", systemImage: "house", value: "home") { tab("home") { page(for: "home") } }
            // Plain tabs, no TabSection: with one, tvOS's sidebar doesn't open
            // from the remote (developer.apple.com/forums/thread/760888).
            ForEach(Array(plan.entries.enumerated()), id: \.offset) { _, entry in
                if case .library(let view) = entry {
                    Tab(view.name ?? "Library", systemImage: icon(for: view), value: view.id) { tab(view.id) { page(for: view.id) } }
                } else if case .audiobooks = entry {
                    Tab("Audiobooks", systemImage: "headphones", value: "audiobooks") { tab("audiobooks") { page(for: "audiobooks") } }
                } else if case .more = entry {
                    #if os(iOS)
                    if plan.folded {
                        // A compact width: your picture, opening your page (Downloads,
                        // Settings, and the libraries without a tab).
                        Tab(value: "more") { tab("more") { page(for: "more") } } label: {
                            Label {
                                Text(session.account.userName)
                            } icon: {
                                if let profileIcon { Image(uiImage: profileIcon) } else { Image(systemName: "person.crop.circle") }
                            }
                        }
                    } else {
                        Tab("More", systemImage: "square.grid.2x2", value: "more") { tab("more") { page(for: "more") } }
                    }
                    #else
                    Tab("More", systemImage: "square.grid.2x2", value: "more") { tab("more") { page(for: "more") } }
                    #endif
                }
            }
            if app.downloads != nil && !Self.placesInMenu {
                Tab("Downloads", systemImage: "arrow.down.circle", value: "downloads") { tab("downloads") { page(for: "downloads") } }
            }
            Tab("Search", systemImage: "magnifyingglass", value: "search", role: .search) {
                tab("search") { page(for: "search") }
            }
            if !Self.placesInMenu {
                Tab("Settings", systemImage: "gearshape", value: "settings") { tab("settings") { page(for: "settings") } }
            }
        }
        // The system's sidebar: the TV's along the left (opened from the
        // page's left edge), the iPad's a bar on top that opens into one; an
        // iPhone keeps its tab bar. (The top row ran off the TV's screen with
        // four libraries, Search and Settings.)
        .tabViewStyle(.sidebarAdaptable)
        #if os(tvOS)
        .modifier(SidebarHeader(name: session.account.userName, avatar: profileIcon))
        #elseif os(iOS)
        .modifier(MusicAccessory())
        .modifier(SidebarProfileHeader(app: app))
        #endif
        .onChange(of: selection) { _, tab in recordOpen(tab) }
        .onChange(of: app.pendingTab) { _, tab in
            guard let tab else { return }
            go(to: tab)
            app.pendingTab = nil
        }
    }

    /// A tab's page: on the TV the page itself (the stack is around the
    /// tabs), elsewhere in a stack of its own.
    @ViewBuilder
    private func tab<Page: View>(_ id: String, @ViewBuilder _ page: @escaping () -> Page) -> some View {
        #if os(tvOS)
        page().readsPageWidth()
        #else
        RoutedStack(initial: id == "home" ? app.launchRoute : [], active: selection == id) { page() }
        #endif
    }

    private func retryLibrariesIfNeeded() {
        guard app.libraries.isEmpty, !loadingLibraries else { return }
        libraryRetryTask?.cancel()
        libraryRetryTask = Task { await loadLibraries() }
    }

    private func loadLibraries() async {
        guard !loadingLibraries else { return }
        loadingLibraries = true
        defer { loadingLibraries = false }

        let key = "views-\(session.id)"
        if let cached = await ContentCache.shared.value([BaseItem].self, for: key) {
            guard !Task.isCancelled, app.session?.id == session.id, app.session?.server.url == session.server.url else { return }
            apply(cached) { _ in true }
        }
        // Single-flight through `app.fetchUserViews` so Home and MainTabView
        // never fire duplicate `/UserViews` requests on launch. Retry gently
        // (macOS/iOS Local Network prompt may still be waiting for approval).
        var fresh: [BaseItem]?
        for attempt in 0..<3 where fresh == nil && !Task.isCancelled {
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(1 << min(attempt, 3)))
                guard !Task.isCancelled else { return }
            }
            fresh = try? await app.fetchUserViews(for: session)
        }
        guard !Task.isCancelled, let fresh else { return }
        guard app.session?.id == session.id, app.session?.server.url == session.server.url else { return }
        TraceFile.write("app", "libraries: " + fresh.map { "\($0.name ?? "?") [\($0.collectionType ?? "nil") \($0.id)]" }.joined(separator: " | "))
        // Books libraries without audiobooks (e-books) get no tab.
        let withAudiobooks: Set<String> = await MetadataTraffic.asBackground {
            await withTaskGroup(of: String?.self) { group in
                for lib in fresh where lib.collectionType == "books" {
                    group.addTask { [client = session.client] in
                        var q = ItemQuery(parentId: lib.id, includeItemTypes: [.audioBook], limit: 1)
                        q.fields = []
                        q.imageTypes = []
                        q.enableTotalRecordCount = false
                        guard let page = try? await client.items(q), !page.items.isEmpty else { return nil }
                        return lib.id
                    }
                }
                var out: Set<String> = []
                for await id in group { if let id { out.insert(id) } }
                return out
            }
        }
        guard !Task.isCancelled, app.session?.id == session.id, app.session?.server.url == session.server.url else { return }
        audiobookLibraries = withAudiobooks
        apply(fresh) { withAudiobooks.contains($0.id) }
        await ContentCache.shared.store(fresh, for: key)
        // If Home failed earlier while waiting for the macOS/iOS Local Network
        // prompt and our retry loop just reached the server, trigger Home reload
        // AFTER `apply(fresh)` so `app.libraries` is already populated.
        if app.homeNeedsRecovery { app.contentChanged() }
        // Run deferred library counts & search indexing as structured child
        // tasks so SwiftUI `.task` cancellation tears them down cleanly on
        // account switch, sign-out, or URL failover.
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                await countLibraries(fresh)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                await app.refreshSearchIndex()
            }
        }
    }

    /// What each library holds, for Settings → Libraries ("612 films").
    /// Bounded to 2 concurrent queries so SQLite-backed servers stay responsive.
    private func countLibraries(_ views: [BaseItem]) async {
        let targets = views.compactMap { view -> (String, [ItemKind])? in
            guard let kinds = LibraryWords.countedKinds(view.collectionType) else { return nil }
            return (view.id, kinds)
        }
        let counts: [String: Int] = await MetadataTraffic.asBackground {
            var counts: [String: Int] = [:]
            await withTaskGroup(of: (String, Int?).self) { group in
                var next = 0
                func enqueue() {
                    guard next < targets.count else { return }
                    let (id, kinds) = targets[next]
                    next += 1
                    group.addTask { [client = session.client] in
                        var q = ItemQuery(parentId: id, includeItemTypes: kinds, limit: 0)
                        q.fields = []
                        q.imageTypes = []
                        return (id, try? await client.items(q, timeout: 20).totalRecordCount)
                    }
                }
                for _ in 0..<min(2, targets.count) { enqueue() }
                for await (id, n) in group {
                    if let n { counts[id] = n }
                    enqueue()
                }
            }
            return counts
        }
        guard !Task.isCancelled, app.session?.id == session.id, app.session?.server.url == session.server.url else { return }
        app.libraryCounts = counts
    }

    private func apply(_ views: [BaseItem], hasAudiobooks: (BaseItem) -> Bool) {
        // Most used first (Movies and TV Shows until there's history).
        let views = app.libraryUsage.ordered(views)
        app.libraries = views
        var next = SidebarPlan(views: views, maxTabs: Self.libraryTabs(compact: compact), hidden: app.settings.hiddenLibraries, hasAudiobooks: hasAudiobooks)
        if compact { next = next.foldedForPhone() }
        if next != plan { plan = next }
        app.libraryPlan = next
        app.collectionLibraries = next.collections
    }

    /// A library shown or hidden in Settings: the tabs again, at once.
    private func reapply() {
        guard !app.libraries.isEmpty else { return }
        let books = audiobookLibraries
        apply(app.libraries) { books?.contains($0.id) ?? true }
    }

    /// Icons of a weight: tab bars fill them, and a filled TV or folder is a
    /// solid slab beside an open film strip (TV Shows looked lit).
    private func icon(for view: BaseItem) -> String { LibraryIcon.symbol(for: view) }
}

/// A library's symbol, by its kind.
enum LibraryIcon {
    static func symbol(for view: BaseItem) -> String {
        switch view.collectionType {
        case "movies": "film"
        case "tvshows": "play.tv"
        case "boxsets": "square.stack"
        case "music": "music.note"
        case "books": "books.vertical"
        case "homevideos": "video"
        case "playlists": "list.and.film"
        default: "film.stack"
        }
    }
}

extension View {
    /// The profile corner on every page's navigation bar (iPhone, iPad); the
    /// Mac's window has one toolbar for all its pages, set around the tabs.
    @ViewBuilder func pageToolbar(_ app: AppModel) -> some View {
        #if os(macOS)
        self
        #else
        profileToolbar(app)
        #endif
    }
}

#if os(tvOS) || os(iOS)
/// The tab bar's picture of you: your Jellyfin picture (else your initials),
/// round, as an image the tab bar draws as it is (not as a template).
@MainActor
enum ProfileIcon {
    /// In a sidebar's header.
    static let size: CGFloat = 40
    /// In a phone's tab bar, the size of the tabs' symbols beside it.
    static let tabSize: CGFloat = 26

    static func make(session: UserSession, size: CGFloat = size) async -> UIImage? {
        let account = session.account
        let scale: CGFloat = 3
        var picture: CGImage?
        if let tag = account.imageTag {
            let px = Int(size * scale)
            let request = ImageRequest(url: session.client.userImageURL(userId: account.userId, tag: tag, size: px), maxPixelSize: px)
            picture = try? await ImagePipeline.shared.image(for: request)
        }
        let view = ZStack {
            Monogram(account.userName, size: size)
            if let picture { Image(decorative: picture, scale: scale).resizable().scaledToFill() }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
    }
}
#endif

/// One place's page. Equatable (on what it shows), so a parent re-rendering
/// — a tab switch — doesn't re-run its body: pages read the environment,
/// which SwiftUI can't compare, so without this every page and everything
/// in it was re-evaluated on every switch (~80 ms on the Mac).
struct PlacePage: View, Equatable {
    let id: String
    let plan: SidebarPlan

    nonisolated static func == (a: Self, b: Self) -> Bool {
        guard a.id == b.id else { return false }
        // Fixed pages don't depend on the dynamic library sidebar plan; keep
        // them stable so `loadLibraries()` updates never churn HomeView.
        if a.id == "home" || a.id == "search" || a.id == "downloads" || a.id == "settings" { return true }
        return a.plan == b.plan
    }

    var body: some View {
        switch id {
        case "home": HomeView()
        case "search": SearchView()
        case "downloads": DownloadsView()
        case "settings": SettingsView()
        default:
            ForEach(Array(plan.entries.enumerated()), id: \.offset) { _, entry in
                if case .library(let view) = entry, view.id == id {
                    if view.collectionType == "music" { MusicLibraryView(library: view) } else { LibraryView(library: view) }
                }
                else if case .audiobooks(let libraries) = entry, id == "audiobooks" { AudiobookLibraryView(libraries: libraries) }
                else if case .more(let libraries) = entry, id == "more" {
                    #if os(iOS)
                    if plan.folded { YouPage(libraries: libraries) } else { MoreLibrariesView(libraries: libraries) }
                    #else
                    MoreLibrariesView(libraries: libraries)
                    #endif
                }
            }
        }
    }
}

/// A NavigationStack that owns its path and exposes `\.navigate` so any
/// descendant (a card deep inside a shelf) can push a route.
struct RoutedStack<Root: View>: View {
    @State private var ownPath: [Route]
    /// A path kept by the caller instead (the Mac's, one per place).
    private let external: Binding<[Route]>?
    @State private var lastPush: ContinuousClock.Instant?
    /// The stack routes from outside any page (`app.pendingRoute`) land in:
    /// with a stack per tab, the selected tab's.
    let active: Bool
    let root: () -> Root

    init(initial: [Route] = [], active: Bool = true, @ViewBuilder root: @escaping () -> Root) {
        _ownPath = State(initialValue: initial)
        external = nil
        self.active = active
        self.root = root
    }

    init(path: Binding<[Route]>, @ViewBuilder root: @escaping () -> Root) {
        _ownPath = State(initialValue: [])
        external = path
        active = true
        self.root = root
    }

    private var path: Binding<[Route]> { external ?? $ownPath }

    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack(path: path) {
            root()
                .readsPageWidth()
                .pageToolbar(app)
                .navigationDestination(for: Route.self) { route in
                    destination(route).readsPageWidth().pageToolbar(app)
                }
        }
        .environment(\.navigate, NavigateAction { push($0) })
        .onChange(of: app.pendingRoute) { _, route in
            guard active, let route else { return }
            push(route)
            app.pendingRoute = nil
        }
    }

    /// One push per page: a double tap (or a second push mid-animation) is
    /// dropped — the same page twice in a row is never what was meant, and
    /// SwiftUI's navigation has crashed on a path changing under it.
    private func push(_ route: Route) {
        if path.wrappedValue.last == route { return }
        if let last = lastPush, ContinuousClock.now - last < .milliseconds(450) { return }
        lastPush = .now
        path.wrappedValue.append(route)
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case .item(let item):
            if item.kind == .playlist { PlaylistPage(playlist: item) } else { ItemDetailView(item: item) }
        case .person(let person): PersonPage(person: person)
        case .library(let library):
            if library.collectionType == "books" { AudiobookLibraryView(libraries: [library]) }
            else if library.collectionType == "playlists" { PlaylistsPage(library: library) }
            else if library.collectionType == "music" { MusicLibraryView(library: library) }
            else { LibraryView(library: library) }
        case .grid(let spec): CollectionPage(spec: spec)
        case .arrivals(let spec): ArrivalsPage(spec: spec)
        case .profile: ProfileView()
        case .audiobook(let id): AudiobookDetailView(bookId: id)
        case .album(let album): AlbumPage(album: album)
        case .artist(let artist): ArtistPage(artist: artist)
        case .musicGrid(let grid): MusicGridPage(grid: grid)
        case .queue: QueuePage()
        case .downloads: DownloadsView()
        case .downloadedShow(let id): DownloadedShowView(seriesId: id)
        case .settings(let page):
            switch page {
            case "themes": ThemesView()
            case "capabilities": CapabilitiesView()
            #if DEBUG
            case "budgets": BudgetsView()
            #endif
            // Everything else is a section of the one Settings page.
            default: SettingsView(start: page == "root" ? nil : page)
            }
        }
    }
}

#if os(iOS)
/// The song playing, above the tab bar (as in Music), on iPhone and iPad.
private struct MusicAccessory: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: app.music != nil && app.playback == nil) {
                if let player = app.music { MiniPlayer(player: player) }
            }
        } else {
            content.safeAreaInset(edge: .bottom) {
                if let player = app.music, app.playback == nil { MiniPlayer(player: player).background(.bar) }
            }
        }
    }
}
#endif

#if os(tvOS)
/// You at the top of the TV's sidebar: your picture and name, in sidebar-title
/// type, not selectable. tvOS's sidebar needs a header — without one, Menu
/// and Up from the page don't reach it and it never opens — and stops
/// opening past seven tabs (developer.apple.com/forums/thread/769884), so
/// you're here, not a tab (your page is in Settings → Profile).
private struct SidebarHeader: ViewModifier {
    let name: String
    let avatar: UIImage?

    func body(content: Content) -> some View {
        if #available(tvOS 27.0, *) {
            content.tabViewSidebarHeader {
                HStack(spacing: Space.l) {
                    if let avatar {
                        Image(uiImage: avatar).renderingMode(.original).resizable().frame(width: 44, height: 44).clipShape(.circle)
                    } else {
                        Image(systemName: "person.crop.circle").font(.symbol)
                    }
                    Text(name).font(.lineTitle)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.xl)
                .padding(.vertical, Space.m)
                .focusable(false)
                .accessibilityIdentifier("sidebar.title")
            }
        } else {
            content
        }
    }
}
#endif

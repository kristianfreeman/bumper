import AppCore
import AVFoundation
import DesignSystem
import Foundation
import Instrumentation
import JellyfinAPI
import JellyfinMocks
import Network
import Observation
import PlaybackCore
import VLCPlayback
import os
import Synchronization
import TopShelf

/// Process-start reference for the launch → first-content metric.
nonisolated enum LaunchClock {
    nonisolated(unsafe) static var start = ContinuousClock.now
    nonisolated(unsafe) static var recorded = false

    static func markFirstContent() {
        guard !recorded else { return }
        recorded = true
        let elapsed = start.duration(to: .now)
        Metrics.shared.record(.launchToFirstContent, elapsed)
        Perf.event("launch.firstContent", "\(elapsed.milliseconds) ms")
        PerfRecorder.shared.writeIfChanged()
    }
}

nonisolated struct PlaybackRequest: Identifiable, Sendable {
    let id = UUID()
    var item: BaseItem
    var resume: Bool
    var mediaSourceId: String?
    var audioIndex: Int?
    var subtitleIndex: Int?
    /// Background: plays on and on (next episode, then back to the first)
    /// and tells the server nothing — nothing marked watched, no
    /// resume points, Continue Watching and Next Up untouched.
    var background = false
    /// A playlist's items after this one, played in turn.
    var sequence: [BaseItem] = []
    /// A test play (the playback sweep): Background, and nothing on the
    /// TV's Now Playing or the phone, nothing remembered for the show.
    var quiet = false
}

/// Launch configuration, parsed once from the process arguments.
nonisolated struct LaunchOptions: Sendable {
    /// Talk to the in-process mock server instead of a real one.
    var mock = false
    /// Always show the performance HUD (UI tests read metrics from it).
    var perfHUD = false
    /// Start from a clean slate (no saved servers, no caches).
    var reset = false
    /// Scale for mock server latency (UI tests can simulate slow servers).
    var mockLatencyMs: Int?
    /// Directory of real media (+ manifest.json) the mock server streams.
    var mockMedia: String?
    /// Or a `mock-media-server` on another machine (real Apple TV runs).
    var mockMediaURL: URL?
    /// `-mockBooksURL <url>`: audiobooks served by another machine (device tests).
    var mockBooksURL: URL?
    /// Item id to start playing immediately (perf tests / engine validation).
    var autoplay: String?
    /// `-autoplayBackground`: autoplay as Background — the server is told
    /// nothing (no progress, nothing marked watched): measuring a real library.
    var autoplayBackground = false
    /// `-autoplaySubtitles ass|bitmap|text`: autoplay with a subtitle of that kind on.
    var autoplaySubtitles: String?
    /// `-libraryMatrix`: one item for each kind of file in the library
    /// (container, codecs, size, scan, range, audio, subtitles), written to
    /// Library/Caches/perf/library-matrix.json for scripts/device-library-matrix.sh.
    var libraryMatrix = false
    /// `-sweep`: every kind of file in the library played in turn, a few
    /// seconds each, in one launch — quiet Background plays
    /// (scripts/device-sweep.sh). `-sweepSeconds <s>` each (3),
    /// `-sweepFrom <n>` to carry on from there, `-sweepSubtitles` with a
    /// subtitle on where the file has one (the hardest kind it has),
    /// `-sweepAt 0.5` from that far through each instead (deep resumes).
    var sweep = false
    var sweepAt: Double?
    var sweepSeconds: Double = 3
    var sweepFrom = 0
    var sweepSubtitles = false
    /// Self-driven scroll benchmark (no XCUITest overhead in the numbers).
    var benchmark = false
    /// Deep link for tests: `item:<id>`, `person:<id>` or `grid:<libraryId>`.
    var route: String?
    /// `-searchQuery <words>`: pre-fills Search (UI and in-process tests).
    var searchQuery: String?
    /// Raw arguments used to build these options (for `-searchEndpoint`, etc.).
    var arguments: [String] = []
    /// Serve the mock over a real loopback socket (needed for AVPlayer).
    var mockHTTP = false
    /// `-mockPort <n>`: that socket's port; 0 is any free one (UI tests
    /// running side by side, each simulator on the Mac's own loopback).
    var mockPort: UInt16 = 8097
    /// `-mock -mockOnboarding`: start signed out, with the mock server listed (onboarding tests).
    var mockOnboarding = false
    /// `-mock -mockOnboarding -mockCloudSignIn`: seed an in-memory CloudKit entry
    /// so tvOS/iOS UI tests exercise the real `AppRoot -> RootView -> cloudSignIn` path.
    var mockCloudSignIn = false
    /// Start a sleep timer of this many seconds (tests).
    var sleepAfterSeconds: Int?
    /// Run the seek benchmark once playback starts (scripts/seek-bench.sh).
    var seekBench = false
    /// Don't prepare playback on Play focus (before/after measurements).
    var noPrepare = false
    /// Delay `-autoplay` by this many seconds (lets a `-route item:` detail
    /// page prepare first — the "focus Play, then press" path).
    var autoplayAfterSeconds: Double?
    /// `-startAt <s>`: autoplay resumes from here (a stand-in resume point).
    var startAtSeconds: Double?
    /// Names the benchmark's result file (seekbench-<tag>.json), so a device
    /// run can't pick up an earlier run's result.
    var benchTag: String?
    /// Simulated server latency for media requests (-mockHTTP).
    var mediaLatencyMs: Int?
    /// Stand-in HDMI mode switch duration (ms) for measuring overlap in the simulator.
    var simulateModeSwitchMs: Int?
    /// Pretend to be another Apple TV model (e.g. AppleTV6,2) for capability rules.
    var simulateModel: String?
    /// `-memoryGuardAt <MB>`: the subtitle memory guard trips with this much
    /// left (a very high one trips at once: checking the swap on a device).
    var memoryGuardMB: Int?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.arguments = arguments
        mock = arguments.contains("-mock")
        Silence.on = (mock && !arguments.contains("-sound")) || arguments.contains("-silent")   // -silent: a real server, no sound (diagnosis runs)
        // `-quickTimers` (UI tests): the app's deliberate waits at a fifth.
        // Set every launch, so an in-process test's can't carry into the next.
        Pace.scale = arguments.contains("-quickTimers") ? 0.2 : 1
        perfHUD = arguments.contains("-perfHUD")
        reset = arguments.contains("-reset")
        benchmark = arguments.contains("-benchmark")
        mockHTTP = arguments.contains("-mockHTTP")
        if let i = arguments.firstIndex(of: "-mockPort"), i + 1 < arguments.count, let port = UInt16(arguments[i + 1]) { mockPort = port }
        mockOnboarding = arguments.contains("-mockOnboarding")
        mockCloudSignIn = arguments.contains("-mockCloudSignIn")
        if let i = arguments.firstIndex(of: "-simulateModel"), i + 1 < arguments.count { simulateModel = arguments[i + 1] }
        if let i = arguments.firstIndex(of: "-simulateModeSwitch"), i + 1 < arguments.count { simulateModeSwitchMs = Int(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-route"), i + 1 < arguments.count { route = arguments[i + 1] }
        if let i = arguments.firstIndex(of: "-searchQuery"), i + 1 < arguments.count { searchQuery = arguments[i + 1] }
        if let i = arguments.firstIndex(of: "-mockLatency"), i + 1 < arguments.count { mockLatencyMs = Int(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-mockMedia"), i + 1 < arguments.count { mockMedia = arguments[i + 1] }
        if let i = arguments.firstIndex(of: "-mockMediaURL"), i + 1 < arguments.count { mockMediaURL = URL(string: arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-mockBooksURL"), i + 1 < arguments.count { mockBooksURL = URL(string: arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-sleepAfter"), i + 1 < arguments.count { sleepAfterSeconds = Int(arguments[i + 1]) }
        seekBench = arguments.contains("-seekBench")
        noPrepare = arguments.contains("-noPrepare")
        if let i = arguments.firstIndex(of: "-autoplayAfter"), i + 1 < arguments.count { autoplayAfterSeconds = Double(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-startAt"), i + 1 < arguments.count { startAtSeconds = Double(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-benchTag"), i + 1 < arguments.count { benchTag = arguments[i + 1] }
        if let i = arguments.firstIndex(of: "-mediaLatency"), i + 1 < arguments.count { mediaLatencyMs = Int(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-autoplay"), i + 1 < arguments.count { autoplay = arguments[i + 1] }
        autoplayBackground = arguments.contains("-autoplayBackground")
        if let i = arguments.firstIndex(of: "-autoplaySubtitles"), i + 1 < arguments.count { autoplaySubtitles = arguments[i + 1] }
        libraryMatrix = arguments.contains("-libraryMatrix")
        sweep = arguments.contains("-sweep")
        if let i = arguments.firstIndex(of: "-sweepSeconds"), i + 1 < arguments.count, let s = Double(arguments[i + 1]) { sweepSeconds = s }
        if let i = arguments.firstIndex(of: "-sweepFrom"), i + 1 < arguments.count, let n = Int(arguments[i + 1]) { sweepFrom = n }
        sweepSubtitles = arguments.contains("-sweepSubtitles")
        if let i = arguments.firstIndex(of: "-sweepAt"), i + 1 < arguments.count { sweepAt = Double(arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "-memoryGuardAt"), i + 1 < arguments.count { memoryGuardMB = Int(arguments[i + 1]) }
    }
}

@MainActor
@Observable
final class AppModel {
    /// Watched or not, as set here, by item: every card shows it at once
    /// (before the server answers or any page reloads).
    private(set) var playedNow: [String: Bool] = [:]
    /// Favourite or not, as set here, by item.
    private(set) var favoriteNow: [String: Bool] = [:]
    /// Items whose resume position was cleared locally ("Start Over Next Time"
    /// or marked watched): progress bars and Continue Watching drop them at once.
    private(set) var clearedResume: Set<String> = []
    /// Bumps synchronously on every local watched/favourite/resume mutation so
    /// every open list reconciles in 0 ms before the server round trip returns.
    private(set) var localStateChanges = 0
    /// Counts changes to what the pages show — something marked watched,
    /// something added on the server, back in the app after a while: Home
    /// and an open library or collection reload quietly on each.
    private(set) var contentChanges = 0

    func isPlayed(_ item: BaseItem) -> Bool { playedNow[item.id] ?? item.isPlayed }
    func isFavorite(_ item: BaseItem) -> Bool { favoriteNow[item.id] ?? item.isFavorite }
    func hasResume(_ item: BaseItem) -> Bool { !clearedResume.contains(item.id) && !isPlayed(item) && item.resumePosition != nil }

    /// Marks an item watched or not — the one way the app does it.
    func setPlayed(_ item: BaseItem, _ played: Bool) {
        playedNow[item.id] = played
        if played { clearedResume.insert(item.id) }
        localStateChanges += 1
        guard let client = session?.client else { return }
        Task {
            try? await client.setPlayed(played, itemId: item.id)
            contentChanges += 1
        }
    }

    /// Marks an item favourite or not — updates lists and menus immediately.
    func setFavorite(_ item: BaseItem, _ favorite: Bool) {
        favoriteNow[item.id] = favorite
        localStateChanges += 1
        guard let client = session?.client else { return }
        Task {
            try? await client.setFavorite(favorite, itemId: item.id)
            contentChanges += 1
        }
    }

    /// Continue Watching: what the user removed (id → when), the same on
    /// every device of the account (Jellyfin keeps it beside the queue).
    /// Playing a thing again brings it back.
    private(set) var removedFromContinueWatching: [String: Date] = [:]

    /// What Home builds Continue Watching with.
    var continueWatchingFilter: ContinueWatchingFilter {
        ContinueWatchingFilter(removed: removedFromContinueWatching, window: settings.continueWatchingWindow)
    }

    /// Home builds the row again (the window changed).
    func continueWatchingChanged() { contentChanges += 1 }

    /// Something was watched (or stopped part-way): the pages load again.
    func contentChanged() { contentChanges += 1 }

    func removeFromContinueWatching(_ item: BaseItem) {
        removedFromContinueWatching[item.id] = .now
        saveRemoved()
        localStateChanges += 1
        Task { await syncContinueWatching() }
        contentChanges += 1
    }

    /// Keeps it in Continue Watching, from the start: the server forgets
    /// where it was left.
    func startOverNextTime(_ item: BaseItem) {
        clearedResume.insert(item.id)
        localStateChanges += 1
        guard let client = session?.client else { return }
        Task {
            try? await client.updatePlaybackPosition(itemId: item.id, ticks: 0, lastPlayed: item.userData?.lastPlayedDate ?? .now)
            contentChanges += 1
        }
    }

    private static let removedKey = "bumper.continueWatching.removed"
    private var removedDefaultsKey: String? { session.map { "continueWatching.removed.\($0.id)" } }

    private func loadRemoved() {
        removedFromContinueWatching = ContinueWatching.decode(removedDefaultsKey.flatMap { defaults.string(forKey: $0) })
    }

    private func saveRemoved() {
        if let key = removedDefaultsKey { defaults.set(ContinueWatching.encode(removedFromContinueWatching), forKey: key) }
    }

    /// Ours and the server's together; the server gets anything it lacks.
    private func syncContinueWatching() async {
        guard let client = session?.client, !options.mock else { return }
        guard let prefs = try? await client.customPreferences() else { return }
        let theirs = ContinueWatching.decode(prefs[Self.removedKey])
        let merged = ContinueWatching.merge(removedFromContinueWatching, theirs)
        if merged != removedFromContinueWatching {
            removedFromContinueWatching = merged
            saveRemoved()
            contentChanges += 1
        }
        if merged != theirs {
            do { try await client.setCustomPreferences([Self.removedKey: ContinueWatching.encode(merged)]) }
            catch { TraceFile.write("continue", "sync failed: \(error)") }
        }
    }

    let options: LaunchOptions
    let settings: AppSettings
    let accounts: AccountStore
    let themes: ThemeStore
    let sleepTimer = SleepTimer()
    /// The subtitles and audio last chosen in each show (for its next episode).
    let trackMemory: TrackMemory
    /// Which libraries get used most (orders the sidebar, Home and the Top Shelf).
    let libraryUsage: LibraryUsage
    /// The server's libraries, most used first (set as the sidebar loads them).
    var libraries: [BaseItem] = []
    /// Words → filters (services/search, falling back to the device's own reading).
    let search: SmartSearch
    /// On-device catalog index for instant, typo-tolerant search across all libraries.
    let searchIndex = SearchIndex()
    /// Judges which subtitle the server found fits (Clef 2 on the search service, else on the device).
    let subtitleRanker: SubtitleRanker
    /// The queue (per account).
    let queue = QueueStore()
    /// What's focused anywhere in the app, and what's playing (the companion shows both).
    var focusedItem: BaseItem?
    var nowPlaying: NowPlayingInfo?
    /// The video playing now, for the phone to steer (tracks, seeking).
    @ObservationIgnored weak var player: PlayerController?
    @ObservationIgnored lazy var companion = CompanionBridge(app: self)
    @ObservationIgnored private var defaults: UserDefaults = .standard
    let capabilities: DeviceCapabilities
    private(set) var session: UserSession? { didSet { sessionChanged() } }
    /// Films and episodes on this device (iPhone, iPad, Mac; tvOS keeps no
    /// files an app can count on).
    let downloads: DownloadStore?
    /// What Download does without asking (Settings → Storage).
    var defaultDownloadPreset: DownloadPreset { DownloadPreset(rawValue: settings.downloadQuality) ?? .original }
    /// Watch progress the server didn't get yet (offline), per account.
    var outbox: PlaystateOutbox? { session.map { PlaystateOutbox(defaults: defaults, account: $0.account.id) } }
    var playback: PlaybackRequest?
    /// The player floating in Picture in Picture with its screen closed:
    /// held here so it plays on, and taken back when the screen reopens.
    @ObservationIgnored var floatingPlayer: PlayerController?
    /// A page (or tab) to open from outside the app (a Top Shelf link).
    var pendingRoute: Route?
    var pendingTab: String?
    /// The audiobook playing (it keeps playing while you browse) and whether
    /// its Now Playing screen is up.
    var audiobook: AudiobookPlayer?
    var showsAudiobook = false
    /// The music playing (it keeps playing while you browse) and whether
    /// its Now Playing screen is up.
    var music: MusicPlayer?
    var showsMusic = false
    /// Adding another Jellyfin user on this device without signing out the active one.
    var addingAccount = false
    /// Books by id, filled as libraries load (a card navigates by id).
    @ObservationIgnored var audiobooks: [String: Audiobook] = [:]
    /// Box-set libraries, shown as a Collections row on Movies (no tab).
    @ObservationIgnored var collectionLibraries: [BaseItem] = []
    /// True when the previous launch exited uncleanly (crash or Jetsam OOM)
    /// and its logs/playback telemetry are waiting to be submitted in Settings.
    private(set) var hasPendingCrashReport = false
    /// True while Home is showing an unreachable/error state so foreground
    /// return (e.g. granting macOS/iOS Local Network permission) bypasses the
    /// 8-second debounce and reloads immediately.
    @ObservationIgnored var homeNeedsRecovery = false
    /// Every library and where it is in the app (Settings → Libraries).
    var libraryPlan: SidebarPlan?
    /// How many things each library holds (films, shows, audiobooks…), by id.
    var libraryCounts: [String: Int] = [:]

    @ObservationIgnored private var prewarmed: [String: (Task<PlaybackPlan, any Error>, ContinuousClock.Instant)] = [:]
    private static let log = Perf.logger("app")
    /// Guards process-wide crash session startup so multi-window macOS/iPadOS
    /// launches creating additional `AppModel` instances never re-run
    /// `beginSession()` and mistake an active first window for a crash.
    private static let crashSessionStarted = Atomic<Bool>(false)

    /// What an in-process view test (Tests/AppFeaturesTests) swaps in, so
    /// a model keeps nothing of the app's or another test's: settings of its
    /// own, a Keychain in memory, a downloads folder of its own, and a
    /// backend that plays nothing. Links never reach the system: they go to
    /// `openLink` (a test must never open a browser on the Mac it runs on).
    struct StandIns {
        var defaults: UserDefaults
        var keychain = Keychain.inMemory()
        var downloads: URL
        var engine: ((EngineKind) -> any PlayerEngine)?
        var openLink: (URL) -> Void = { _ in }
    }

    @ObservationIgnored let standIns: StandIns?

    init(options: LaunchOptions = LaunchOptions(), standIns: StandIns? = nil) {
        self.options = options
        self.standIns = standIns
        self.search = SmartSearch.configured(arguments: options.arguments)
        self.subtitleRanker = SubtitleRanker.configured(arguments: options.arguments)
        let built = (Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date })
            .map { $0.formatted(.iso8601) } ?? "?"
        MainThreadWatch.start()
        if standIns == nil && !options.mock {
            let (exchanged, _) = Self.crashSessionStarted.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing)
            if exchanged {
                TraceFile.rotateIfNeeded()
                CrashTrap.install()
                CrashSessionStore.shared.beginSession()
            }
            hasPendingCrashReport = CrashSessionStore.shared.hasPendingCrash
        }
        TraceFile.write("app", "launch \(PerfRecorder.deviceModel) build \(built) args: \(ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "))")
        let defaults = standIns?.defaults ?? (options.mock ? UserDefaults(suiteName: "mock")! : .standard)
        downloads = Self.makeDownloads(mock: options.mock, reset: options.reset, directory: standIns?.downloads)
        if options.reset {
            defaults.removePersistentDomain(forName: options.mock ? "mock" : Brand.bundleIdentifier)
            Task { await ContentCache.shared.removeAll(); await ImagePipeline.shared.removeAll() }
        }
        let protocols: [AnyClass] = options.mock && !options.mockHTTP ? [MockJellyfinProtocol.self] : []
        if options.mock || options.mockHTTP {
            ImagePipeline.shared.configure(protocolClasses: protocols)
            if let ms = options.mockLatencyMs { MockJellyfinProtocol.latency.withLock { $0 = .milliseconds(ms) } }
            if let base = options.mockBooksURL {
                do { try MockBooks.configure(remote: base) } catch { TraceFile.write("app", "mock books at \(base.absoluteString) failed: \(error)") }
            }
            if let base = options.mockMediaURL {
                do {
                    try MockMedia.configure(remote: base)
                    TraceFile.write("app", "mock media at \(base.absoluteString)")
                } catch {
                    TraceFile.write("app", "mock media at \(base.absoluteString) failed: \(error)")
                }
            } else if let dir = options.mockMedia {
                MockMedia.configure(directory: URL(filePath: dir))
            }
        }
        #if os(tvOS)
        let sharedServers: Keychain? = (standIns != nil || options.mock)
            ? nil
            : Keychain(service: "\(Brand.bundleIdentifier).shared", userIndependent: true)
        #else
        let sharedServers: Keychain? = nil
        #endif
        accounts = AccountStore(
            defaults: defaults,
            keychain: standIns?.keychain ?? Keychain(service: Brand.bundleIdentifier + (options.mock ? ".mock" : "")),
            sharedServers: sharedServers,
            protocolClasses: protocols
        )
        let initialAccountId = accounts.activeAccountId
        // Your preferences from your other devices (iCloud), before they're read.
        let sync = options.mock ? nil : SettingsSync(defaults: defaults, accountId: initialAccountId)
        settings = AppSettings(defaults: defaults)
        if let initialAccountId { settings.attach(account: initialAccountId) }
        sync?.pull()
        settings.reloadSynced()
        if sync != nil {
            let found = SettingsSync.keys.filter { NSUbiquitousKeyValueStore.default.object(forKey: $0) != nil }.count
            TraceFile.write("settings", "iCloud settings: \(found) of \(SettingsSync.keys.count); iCloud account: \(FileManager.default.ubiquityIdentityToken != nil)")
        }
        settings.sync = sync
        sync?.seed()
        themes = ThemeStore(settings: settings)
        sync?.onChange = { [settings, themes] in
            TraceFile.write("settings", "changed on another device")
            settings.reloadSynced()
            themes.reload()
        }
        sync?.start()
        downloads?.allowsCellular = settings.downloadsOverCellular
        libraryUsage = LibraryUsage(defaults: defaults)
        trackMemory = TrackMemory(defaults: defaults)
        // Configure AVAudioSession BEFORE probing DeviceCapabilities so
        // `maximumOutputNumberOfChannels` reports the real receiver/soundbar
        // channel count instead of pre-configuration stereo (2).
        capabilities = Perf.measureSync("capabilities.probe", "launch.capabilities") {
            #if !os(macOS)
            let audio = AVAudioSession.sharedInstance()
            try? audio.setCategory(.playback, mode: .moviePlayback)
            try? audio.setSupportsMultichannelContent(true)
            #if os(tvOS)
            try? audio.setActive(true)
            #else
            if !audio.isOtherAudioPlaying { try? audio.setActive(true) }
            #endif
            #endif
            return DeviceCapabilities.probe()
        }

        if !options.mock {
            accounts.cloud = CloudSignIns()                               // your sign-in on your other devices
        } else if options.mockCloudSignIn {
            let server = ServerRecord(id: "mock-server", name: "Mock Jellyfin", url: MockJellyfinProtocol.baseURL, version: "10.11.11")
            let account = AccountRecord(serverId: server.id, userId: MockJellyfinProtocol.userId, userName: "Tester", imageTag: "avatar1")
            accounts.cloud = MockLaunchCloudSignIns(entry: CloudSignIn(server: server, account: account, token: MockJellyfinProtocol.token))
        }
        var initialSession = accounts.restoreActiveSession()
        if options.mockHTTP, let url = Self.startMockServer(port: options.mockPort) {
            // Fresh session every launch: the loopback URL is what AVPlayer sees.
            let server = ServerRecord(id: "mock-server", name: "Mock Jellyfin (HTTP)", url: url, version: "10.11.11")
            initialSession = accounts.signIn(server: server, result: MockJellyfinProtocol.authenticationResult)
        } else if options.mock && options.mockOnboarding {
            accounts.upsert(server: ServerRecord(id: "mock-server", name: "Mock Jellyfin", url: MockJellyfinProtocol.baseURL, version: "10.11.11"))
            initialSession = nil
        } else if options.mock && initialSession?.server.url != MockJellyfinProtocol.baseURL {
            // Includes a session left over from a -mockHTTP run, whose loopback
            // server died with that process.
            let server = ServerRecord(id: "mock-server", name: "Mock Jellyfin", url: MockJellyfinProtocol.baseURL, version: "10.11.11")
            initialSession = accounts.signIn(server: server, result: MockJellyfinProtocol.authenticationResult)
        }
        self.defaults = defaults
        #if os(iOS) || os(macOS)
        if standIns == nil && !options.mock {
            MetricKitCrashObserver.shared.install { [weak self] in
                Task { @MainActor in self?.hasPendingCrashReport = true }
            }
        }
        #endif
        configureAudioSession()
        InputTrace.install()
        session = initialSession
        if !options.mock, session != nil {
            Task { await self.checkCloudSignIn() }
            if (session?.server.allURLs.count ?? 0) > 1 {
                // Proactively race LAN vs remote at launch so away-from-home
                // launches don't sit on a 15 s dead-LAN timeout before failing over.
                Task { _ = await self.resolveServerAddress() }
            }
            startNetworkMonitor()
        }
        if Platform.isMac && !options.mock { LocalNetworkAccess.ask() }        // the Mac only asks when the app goes looking
        FocusTracker.onFeatured = { [weak self] item in self?.focusedItem = item }
        // Only the TV answers phones: a phone or Mac advertising itself showed
        // up in the phone's list of TVs.
        applyRemoteSetting()
        #if DEBUG
        Task { @MainActor in try? await Task.sleep(for: .seconds(2)); await self.probeSubtitles(); await self.probeDownloads() }
        #endif
        if ProcessInfo.processInfo.arguments.contains("-metricsFile") {
            // Device runs (scripts/device-scroll-check.sh): frame timing to a
            // file every second, read back with devicectl.
            HitchMonitor.shared.start()
            Task { @MainActor in
                let url = PerfRecorder.shared.latestURL.deletingLastPathComponent().appending(path: "metrics.json")
                while true {
                    try? await Task.sleep(for: .seconds(1))
                    try? Metrics.shared.snapshotJSON().write(to: url, atomically: true, encoding: .utf8)
                }
            }
        }
        if let ms = options.simulateModeSwitchMs { DisplayModeManager.simulatedSwitch = .milliseconds(ms) }
        if let s = options.sleepAfterSeconds { sleepTimer.set(seconds: s) }
        if let ms = options.mediaLatencyMs { MockMedia.latency.withLock { $0 = .milliseconds(ms) } }
        if options.libraryMatrix, let client = session?.client { Task { await LibraryMatrix.pick(client: client) } }
        if options.sweep, let client = session?.client { Task { await PlaybackSweep.run(app: self, client: client) } }
        if let id = options.autoplay {
            TraceFile.write("app", "autoplay \(id): session \(session.map { $0.server.url.absoluteString } ?? "none")")
            if let client = session?.client {
                Task {
                    if let delay = options.autoplayAfterSeconds { try? await Task.sleep(for: .seconds(delay)) }
                    do {
                        var item = try await client.item(id: id)
                        if item.kind == .audioBook || item.kind == .folder, let book = await self.audiobook(id: id) {
                            self.listen(book, from: options.startAtSeconds)
                            return
                        }
                        if let start = options.startAtSeconds {
                            if item.userData == nil { item.userData = UserItemData() }
                            item.userData?.playbackPositionTicks = Duration.seconds(start).ticks
                        }
                        if options.autoplayBackground {
                            // A subtitle of the asked kind on (the matrix measures drawing them).
                            let subtitle = options.autoplaySubtitles.flatMap { want in
                                item.mediaSources?.first?.subtitleStreams.first { s in
                                    let c = (s.codec ?? "").lowercased()
                                    let kind = ["pgssub", "dvdsub", "dvd_subtitle", "hdmv_pgs_subtitle", "dvbsub"].contains(c) ? "bitmap" : ["ass", "ssa"].contains(c) ? "ass" : "text"
                                    return kind == want
                                }?.index
                            }
                            self.playback = PlaybackRequest(item: item, resume: true, subtitleIndex: subtitle ?? -1, background: true)
                            return
                        }
                        // Delayed autoplay stands in for pressing the Play button (which resumes).
                        self.play(item, resume: options.autoplayAfterSeconds != nil || options.startAtSeconds != nil)
                    } catch {
                        TraceFile.write("app", "autoplay \(id) failed: \(error)")
                    }
                }
            }
        }
    }

    /// The previous app instance may still be releasing :8097 when we launch
    /// (tests relaunch back to back), so retry briefly before giving up.
    private static func startMockServer(port: UInt16) -> URL? {
        for attempt in 1...20 {
            do { return try MockHTTPServer.shared.start(port: port) } catch {
                if attempt == 20 {
                    log.error("Mock HTTP server failed to start: \(error.localizedDescription, privacy: .public)")
                    TraceFile.write("app", "mock HTTP server failed: \(error.localizedDescription)")
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        return nil
    }

    @ObservationIgnored private var audioSessionObservers: [any NSObjectProtocol] = []

    /// Movie playback mode + multichannel output so 5.1/7.1/Atmos reach the
    /// receiver. On iOS/iPadOS, avoid interrupting another app's music at cold
    /// launch; activate only when playback starts (or when nothing else is playing).
    private func configureAudioSession() {
        #if !os(macOS)                                   // the Mac has no audio session
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setSupportsMultichannelContent(true)
            #if os(tvOS)
            try audio.setActive(true)
            #else
            if !audio.isOtherAudioPlaying {
                try audio.setActive(true)
            }
            #endif
        } catch {
            TraceFile.write("audio", "initial audio session setup failed: \(error.localizedDescription)")
        }
        AudioSessionReport.start()
        if audioSessionObservers.isEmpty {
            let center = NotificationCenter.default
            audioSessionObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    TraceFile.write("audio", "media services reset: restoring audio session")
                    Self.ensureVideoAudioSession()
                    _ = self
                }
            })
            audioSessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self, let rawType, let kind = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                    switch kind {
                    case .began:
                        TraceFile.write("audio", "interruption began")
                        self.player?.pause()
                    case .ended:
                        let opts = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                        TraceFile.write("audio", "interruption ended (shouldResume: \(opts.contains(.shouldResume)))")
                        if self.player != nil {
                            Self.ensureVideoAudioSession()
                            if opts.contains(.shouldResume), !self.isBackgrounded { self.player?.play() }
                        }
                    @unknown default:
                        break
                    }
                }
            })
        }
        #endif
    }

    /// Ensures the shared audio session is active in `.playback` /
    /// `.moviePlayback` with multichannel enabled right before video playback
    /// starts or resumes (recovering cleanly after Siri, calls, or route resets).
    static func ensureVideoAudioSession() {
        #if !os(macOS)
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setSupportsMultichannelContent(true)
            try audio.setActive(true)
        } catch {
            TraceFile.write("audio", "ensureVideoAudioSession failed: \(error.localizedDescription)")
        }
        #endif
    }

    var planner: PlaybackPlanner {
        let budget = SoftwareDecodeBudget.forModel(options.simulateModel ?? PerfRecorder.hardwareModel)
        var planner = PlaybackPlanner(
            capabilities: capabilities, preference: settings.enginePreference, maxBitrate: settings.maxBitrate,
            softwareDecodeCheck: { codec, w, h, fps in budget.allows(codec: codec, pixelRate: Double(w * h) * fps) }
        )
        planner.allowsTranscoding = !settings.disableTranscoding
        return planner
    }

    // MARK: Session

    private static func makeDownloads(mock: Bool, reset: Bool, directory: URL? = nil) -> DownloadStore? {
        guard !Platform.isTV else { return nil }
        guard mock else { return DownloadStore() }
        // Tests: their own folder, and the mock server (a background session can't use one).
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Downloads-mock", directoryHint: .isDirectory)
        if reset { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.default
        config.protocolClasses = [MockJellyfinProtocol.self]
        return DownloadStore(directory: dir, configuration: config)
    }

    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var lastSessionKey: (id: String, url: URL)?

    private func sessionChanged() {
        let nextKey = session.map { ($0.id, $0.server.url) }
        let identityChanged = lastSessionKey?.id != nextKey?.0 || lastSessionKey?.url != nextKey?.1
        lastSessionKey = nextKey

        // Metadata-only rebuilds (e.g. learning a server's LAN alternate URL or
        // refreshing the user's profile avatar tag while keeping the exact same
        // account id and active server URL) must NOT wipe `libraries`,
        // `libraryPlan`, or restart queue/event streams because MainTabView is
        // not recreated when `(session.id, session.server.url)` is unchanged.
        guard identityChanged else { return }

        sessionTask?.cancel()
        foregroundRefreshTask?.cancel()
        foregroundRefreshTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        resolveTaskId = nil
        userViewsTask?.cancel()
        userViewsTask = nil
        userViewsTaskId = nil
        userViewsTaskKey = nil
        userViewsCache = nil
        pendingNetworkChange = false
        LaunchFocusClaim.reset()
        homeNeedsRecovery = false
        DetailPrefetcher.shared.clear()
        playedNow.removeAll()
        favoriteNow.removeAll()
        clearedResume.removeAll()
        libraries = []
        libraryPlan = nil
        libraryCounts = [:]
        audiobooks = [:]
        collectionLibraries = []

        let accountId = session?.id
        // Synchronous atomic scope switch so immediate ContentCache reads from
        // MainTabView / HomeView never race an unstructured actor hop.
        ContentCache.shared.setScopeSync(accountId)
        settings.attach(account: accountId)
        if let sync = settings.sync {
            sync.attach(account: accountId)
            sync.pull()
            settings.reloadSynced()
            sync.seed()
        }
        themes.reload()
        libraryUsage.attach(account: accountId)
        trackMemory.attach(account: accountId)

        guard let session else {
            queueSync?.stop()
            queueSync = nil
            serverEvents?.cancel()
            serverEvents = nil
            removedFromContinueWatching = [:]
            sessionTask = Task {
                guard !Task.isCancelled else { return }
                await searchIndex.clear()
            }
            return
        }
        queue.attach(account: session.id, sleepTimer: sleepTimer, defaults: defaults)
        startQueueSync(session)
        reportCapabilities(session)
        downloads?.use(session.client, for: session.account.id)
        let downloaded = downloadedSearchItems()
        let id = session.id
        sessionTask = Task {
            guard !Task.isCancelled else { return }
            await searchIndex.attach(accountId: id, downloads: downloaded)
        }
    }

    func downloadedSearchItems() -> [BaseItem] {
        downloads?.records.values.filter(\.isDone).map(\.item) ?? []
    }

    /// Hydrates and refreshes the on-device search index for the active session.
    func refreshSearchIndex(force: Bool = false) async {
        guard let session else { return }
        await searchIndex.refresh(client: session.client, accountId: session.id, libraries: libraries, downloads: downloadedSearchItems(), force: force)
    }

    /// Signing in from iCloud: who, while it happens (the first screen says so).
    private(set) var cloudSignIn: String?
    @ObservationIgnored private var cloudSignInTask: Task<Void, Never>?
    @ObservationIgnored private var cloudSignInEntryKey: String?
    @ObservationIgnored private var cloudSignInDismissed = false
    @ObservationIgnored private var attemptedCloudFingerprints: Set<String> = []
    @ObservationIgnored private var suppressedCloudKeys: Set<String> = []

    /// Starts iCloud auto-sign-in in a task owned by `AppModel` (never inside
    /// a conditionally-mounted view's `.task`, which SwiftUI would cancel the
    /// moment `cloudSignIn` swaps `OnboardingView` for the progress screen).
    func startCloudSignIn() {
        guard session == nil, cloudSignIn == nil, cloudSignInTask == nil, !cloudSignInDismissed, accounts.cloud != nil else { return }
        cloudSignInTask = Task { [weak self] in
            guard let self else { return }
            defer { self.cloudSignInTask = nil }
            await self.signInFromCloud()
        }
    }

    /// Cancels an in-flight iCloud sign-in so the user can sign in manually
    /// without being pulled back into auto-sign-in.
    func cancelCloudSignIn() {
        cloudSignInDismissed = true
        if let key = cloudSignInEntryKey { suppressedCloudKeys.insert(key) }
        cloudSignInTask?.cancel()
        cloudSignInTask = nil
        cloudSignInEntryKey = nil
        cloudSignIn = nil
    }

    private static func cloudFingerprint(_ entry: CloudSignIn) -> String {
        let urls = entry.server.allURLs.map(\.absoluteString).sorted().joined(separator: ",")
        return "\(entry.key)|\(entry.token)|\(urls)"
    }

    /// No sign-in on this device, but one on another (iCloud Keychain): sign
    /// in as that person with a sign-in of this device's own — its Quick
    /// Connect code approved with the shared one — or, with Quick Connect
    /// off on the server, the shared sign-in itself.
    func signInFromCloud() async {
        guard session == nil, cloudSignIn == nil, !cloudSignInDismissed, let cloud = accounts.cloud else { return }
        let list = await cloud.load()
        TraceFile.write("accounts", "iCloud sign-ins: \(list.map { String($0.count) } ?? "unknown")\(await cloud.lastError.map { " (\($0))" } ?? "")")
        guard !Task.isCancelled, session == nil, cloudSignIn == nil, !cloudSignInDismissed, let entry = list?.first else { return }
        let fingerprint = Self.cloudFingerprint(entry)
        guard !suppressedCloudKeys.contains(entry.key), !attemptedCloudFingerprints.contains(fingerprint) else { return }

        cloudSignInEntryKey = entry.key
        cloudSignIn = "\(entry.account.userName) on \(entry.server.name)"
        defer {
            cloudSignIn = nil
            cloudSignInEntryKey = nil
        }
        TraceFile.write("accounts", "signing in from iCloud as \(entry.account.userName) on \(entry.server.name)")

        // Probe all known addresses (single or multi-address) with a bounded
        // timeout so an unreachable LAN IP fails fast instead of hanging or
        // looping, and a remote URL can learn Jellyfin's LAN address.
        let info = accounts.clientInfo(forUser: entry.account.userId)
        var server = entry.server
        let probeSession = accounts.makeProbeSession(timeout: 5)
        defer { probeSession.finishTasksAndInvalidate() }
        guard let hit = await ServerReachability.pickReachable(for: server, probe: { url in
            let client = JellyfinClient(baseURL: url, clientInfo: info, session: probeSession)
            return try? await client.publicSystemInfo()
        }) else {
            guard !Task.isCancelled else { return }
            TraceFile.write("accounts", "iCloud sign-in server unreachable for \(entry.server.name)")
            attemptedCloudFingerprints.insert(fingerprint)
            return
        }
        guard !Task.isCancelled, session == nil else { return }
        var discovered = [hit.url]
        if let localURL = ServerReachability.reportedLocalURL(from: hit.info) {
            discovered.append(localURL)
        }
        server = server.merging(addresses: discovered, active: hit.url)

        let authSession = accounts.makeProbeSession(timeout: 8)
        defer { authSession.finishTasksAndInvalidate() }
        let resolvedEntry = CloudSignIn(server: server, account: entry.account, token: entry.token)
        let mine = JellyfinClient(baseURL: server.url, clientInfo: info, session: authSession)
        let theirs = JellyfinClient(baseURL: server.url, clientInfo: info, session: authSession)
            .authenticated(token: entry.token, userId: entry.account.userId)
        do {
            guard try await mine.quickConnectEnabled() else { throw JellyfinError.unauthorized }
            let state = try await mine.quickConnectInitiate()
            try await theirs.quickConnectAuthorize(code: state.code)
            for _ in 0..<10 {
                try Task.checkCancellation()
                if (try? await mine.quickConnectState(secret: state.secret))?.authenticated == true { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            try Task.checkCancellation()
            let result = try await mine.authenticate(quickConnectSecret: state.secret)
            guard !Task.isCancelled, session == nil else { return }
            TraceFile.write("accounts", "signed in from iCloud with this device's own sign-in")
            didSignIn(accounts.signIn(server: server, result: result))
        } catch is CancellationError {
            TraceFile.write("accounts", "iCloud sign-in cancelled")
            return
        } catch {
            guard !Task.isCancelled, session == nil else { return }
            // Quick Connect off (or refused): the shared sign-in, if it still works.
            guard (try? await theirs.currentUser()) != nil else {
                TraceFile.write("accounts", "iCloud sign-in no longer works: \(error)")
                attemptedCloudFingerprints.insert(fingerprint)
                return
            }
            guard !Task.isCancelled, session == nil else { return }
            TraceFile.write("accounts", "signed in from iCloud with the shared sign-in (\(error))")
            didSignIn(accounts.adopt(resolvedEntry))
        }
    }

    /// Signed in here: signed out on another device since (so here too), or
    /// not in iCloud yet (put it there for the others).
    func checkCloudSignIn() async {
        guard let cloud = accounts.cloud, session != nil else { return }
        guard let list = await cloud.load() else {                     // iCloud couldn't say: change nothing
            TraceFile.write("accounts", "iCloud sign-ins unknown: \(await cloud.lastError ?? "?")")
            return
        }
        TraceFile.write("accounts", "iCloud sign-ins: \(list.count)")
        if accounts.signedOutElsewhere(list) { signOutHere(reason: "signed out on another device"); return }
        let learnedNewAddresses = await accounts.shareActive(list)
        if let error = await cloud.lastError { TraceFile.write("accounts", "sharing the sign-in failed: \(error)") }
        if learnedNewAddresses {
            // Another device added a remote/local URL to iCloud: immediately
            // probe and switch if our current URL is unreachable.
            _ = await resolveServerAddress()
        }
    }

    /// Signed out on another device: here too.
    private func signOutHere(reason: String) {
        guard let session else { return }
        suppressedCloudKeys.insert(session.id)
        TraceFile.write("accounts", reason)
        let client = session.client
        Task { try? await client.logout() }
        accounts.signOut(session.account.id)
        self.session = nil
    }

    /// Result of probing all saved addresses for the active server.
    enum ServerResolution: Sendable, Equatable {
        case switched(URL)
        case keptCurrent
        case unreachable
    }

    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastPathFingerprint: String?
    @ObservationIgnored private var pendingNetworkChange = false
    @ObservationIgnored private var foregroundRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var resolveTask: Task<ServerResolution, Never>?
    @ObservationIgnored private var resolveTaskId: UUID?
    @ObservationIgnored private var userViewsTask: Task<[BaseItem], any Error>?
    @ObservationIgnored private var userViewsTaskId: UUID?
    @ObservationIgnored private var userViewsTaskKey: (id: String, url: URL)?
    @ObservationIgnored private var userViewsCache: (key: (id: String, url: URL), views: [BaseItem], fetchedAt: ContinuousClock.Instant)?

    /// Single-flight `/UserViews` fetch with a short 15 s in-memory TTL shared
    /// across `MainTabView` and `HomeView` so launch and recovery never fire
    /// duplicate `/UserViews` queries (neither overlapping nor sequential).
    /// Always keeps a 30 s timeout by default so a busy SQLite-backed LAN or
    /// remote Jellyfin server finishes cleanly instead of failing at 4–15 s.
    func fetchUserViews(for session: UserSession, timeout: TimeInterval = 30.0, force: Bool = false) async throws -> [BaseItem] {
        let key = (session.id, session.server.url)
        if !force, let cached = userViewsCache, cached.key == key,
           ContinuousClock.now - cached.fetchedAt < .seconds(15) {
            return cached.views
        }
        if let existing = userViewsTask, let existingKey = userViewsTaskKey, existingKey == key {
            return try await existing.value
        }
        let client = session.client
        let taskId = UUID()
        let task = Task<[BaseItem], any Error> {
            try await client.userViews(timeout: timeout).items
        }
        userViewsTask = task
        userViewsTaskId = taskId
        userViewsTaskKey = key
        defer {
            if userViewsTaskId == taskId {
                userViewsTask = nil
                userViewsTaskId = nil
                userViewsTaskKey = nil
            }
        }
        let views = try await task.value
        if self.session?.id == session.id, self.session?.server.url == session.server.url {
            userViewsCache = (key: key, views: views, fetchedAt: .now)
        }
        return views
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil, !options.mock else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let fingerprint = "\(path.status)-\(path.availableInterfaces.map(\.name).joined(separator: ","))"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.lastPathFingerprint
                guard previous != nil else {
                    self.lastPathFingerprint = fingerprint
                    return
                }
                guard previous != fingerprint else { return }
                if self.isBackgrounded {
                    // Remember the network changed while backgrounded so
                    // returning to foreground always resolves reachability even
                    // within the 8 s foreground debounce window.
                    self.pendingNetworkChange = true
                    return
                }
                self.lastPathFingerprint = fingerprint
                guard path.status == .satisfied else { return }
                guard let server = self.session?.server, server.allURLs.count > 1, self.playback == nil else { return }
                _ = await self.resolveServerAddress()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.kristianfreeman.bumper.pathmonitor"))
        pathMonitor = monitor
    }

    /// Called on macOS when the Mac wakes from sleep (where `scenePhase` may
    /// stay `.active` without firing a foreground transition).
    func handleSystemWake() {
        guard !options.mock, let server = session?.server, server.allURLs.count > 1, playback == nil else { return }
        pendingNetworkChange = true
        Task { _ = await self.resolveServerAddress() }
    }

    /// Probes every known address for the active server (preferring LAN when
    /// reachable, failing over seamlessly to remote when away from home).
    /// Coalesces concurrent callers onto the same in-flight probe so `HomeView`
    /// never falls through to an error screen while failover is already running.
    @discardableResult
    func resolveServerAddress() async -> ServerResolution {
        if let existing = resolveTask { return await existing.value }
        guard let session else { return .keptCurrent }
        let server = accounts.servers.first(where: { $0.id == session.server.id }) ?? session.server
        guard server.allURLs.count > 1 else { return .keptCurrent }

        let taskId = UUID()
        let task = Task<ServerResolution, Never> { @MainActor [weak self] in
            guard let self else { return .keptCurrent }
            defer {
                if self.resolveTaskId == taskId {
                    self.resolveTask = nil
                    self.resolveTaskId = nil
                }
            }

            let info = self.accounts.clientInfo(forUser: session.account.userId)
            let probeSession = self.accounts.makeProbeSession()
            defer { probeSession.finishTasksAndInvalidate() }

            let hit = await ServerReachability.pickReachable(for: server) { url in
                let client = JellyfinClient(baseURL: url, clientInfo: info, session: probeSession)
                return try? await client.publicSystemInfo(timeout: 3.0)
            }
            guard let hit else { return .unreachable }

            // Learn Jellyfin's advertised LAN address automatically if we connected remotely.
            if let localURL = ServerReachability.reportedLocalURL(from: hit.info) {
                if let updated = self.accounts.mergeAddress(localURL, for: server.id, makeActive: false),
                   updated != session.server,
                   let rebuilt = self.accounts.restoreActiveSession(),
                   self.session?.id == session.id {
                    self.session = rebuilt
                }
            }

            if hit.url != server.url {
                TraceFile.write("network", "switched \(server.name) from \(server.url.host() ?? "?") to \(hit.url.host() ?? "?")")
                if let updated = self.accounts.setActiveURL(hit.url, for: server.id), self.session?.id == session.id {
                    self.session = updated
                    self.contentChanges += 1
                    return .switched(hit.url)
                }
            }
            return .keptCurrent
        }
        resolveTaskId = taskId
        resolveTask = task
        return await task.value
    }

    enum ServerAddressError: LocalizedError {
        case differentServer(found: String, expected: String)
        var errorDescription: String? {
            switch self {
            case .differentServer(let found, let expected):
                "That address belongs to \(found), not \(expected)."
            }
        }
    }

    /// Adds a new (typically remote or updated LAN) address to the active
    /// server after verifying it responds, preserving any previously saved URLs.
    @discardableResult
    func addServerAddress(_ raw: String, makeActive: Bool = true) async throws -> ServerRecord {
        guard let session else { throw JellyfinError.unauthorized }
        guard let url = ServerRecord.normalizeAddress(raw) else { throw JellyfinError.invalidURL }
        let info = try await accounts.anonymousClient(for: url).publicSystemInfo()
        guard info.isSupported else { throw JellyfinError.unsupportedServer(version: info.version ?? "?") }
        if let reportedId = info.id, !reportedId.isEmpty, reportedId != session.server.id {
            throw ServerAddressError.differentServer(found: info.serverName ?? "a different Jellyfin server", expected: session.server.name)
        }
        if let localURL = ServerReachability.reportedLocalURL(from: info) {
            accounts.mergeAddress(localURL, for: session.server.id, makeActive: false)
        }
        guard let updated = accounts.mergeAddress(url, for: session.server.id, makeActive: makeActive) else {
            throw JellyfinError.invalidURL
        }
        if makeActive, let rebuilt = accounts.restoreActiveSession() {
            self.session = rebuilt
            contentChanges += 1
        }
        return updated
    }

    /// Switches the active server to one of its already-saved addresses.
    func selectServerAddress(_ url: URL) {
        guard let session, let rebuilt = accounts.setActiveURL(url, for: session.server.id) else { return }
        self.session = rebuilt
        contentChanges += 1
    }

    /// Removes one saved address from the active server (never the last one).
    func removeServerAddress(_ url: URL) {
        guard let session else { return }
        accounts.removeAddress(url, for: session.server.id)
        if let rebuilt = accounts.restoreActiveSession(), rebuilt.server.url != session.server.url {
            self.session = rebuilt
            contentChanges += 1
        }
    }

    /// Builds and uploads an anonymized, user-initiated diagnostic snapshot
    /// (zero credentials, hostnames, IPs, or usernames) and returns a short
    /// reference code (e.g. `BMP-4K9X`).
    func sendDiagnostics(playbackError: String? = nil) async throws -> String {
        let platformName: String = switch Layout.device {
        case .tv: "tvOS"
        case .mac: "macOS"
        case .pad: "iPadOS"
        case .phone: "iOS"
        }
        let server = session.flatMap { s in accounts.servers.first(where: { $0.id == s.server.id }) ?? s.server }
        let mode = server.map { $0.url.isOnLocalNetwork ? "local" : "remote" } ?? "signed-out"
        let playbackSummary: DiagnosticsReport.PlaybackSummary? = player.map { ctrl in
            ctrl.diagnosticsSummary(errorMessage: playbackError)
        } ?? playbackError.map {
            DiagnosticsReport.PlaybackSummary(
                engine: "unknown", method: "unknown", video: "—", audio: "—",
                decodedFrames: 0, displayedFrames: 0, droppedFrames: 0,
                playedAudioBuffers: nil, lostAudioBuffers: nil, audioRoute: AudioSessionReport.sanitizedSummary(),
                bitrateMbps: nil, positionSeconds: nil, stalls: 0,
                errorMessage: $0
            )
        }
        let prev = CrashSessionStore.shared.snapshotForUpload()
        let report = DiagnosticsReport(
            platform: platformName,
            themeId: themes.theme.id,
            connectionMode: mode,
            savedAddressCount: server?.allURLs.count ?? 0,
            memoryMB: prev.memoryMB,
            previousMemoryMB: prev.previousMemoryMB,
            playback: playbackSummary,
            previousSessionCrashed: prev.previousSessionCrashed,
            previousCrashDetail: prev.previousCrashDetail,
            previousPlayback: prev.previousPlayback,
            previousTraceLines: prev.previousTraceLines.isEmpty ? nil : prev.previousTraceLines
        )
        let code = try await DiagnosticsUploader.send(report)
        if prev.previousSessionCrashed {
            CrashSessionStore.shared.clearPendingCrash()
            hasPendingCrashReport = false
        }
        return code
    }

    func didSignIn(_ session: UserSession) {
        addingAccount = false
        cloudSignInTask?.cancel()
        cloudSignInTask = nil
        cloudSignInEntryKey = nil
        cloudSignIn = nil
        cloudSignInDismissed = false
        suppressedCloudKeys.removeAll()
        attemptedCloudFingerprints.removeAll()
        self.session = session
        startNetworkMonitor()
    }

    func signOut() {
        guard let session else { return }
        let signedOutId = session.id
        suppressedCloudKeys.insert(signedOutId)
        let client = session.client
        Task { try? await client.logout() }
        accounts.signOut(session.account.id)
        self.session = nil
        Task { await ContentCache.shared.removeScope(signedOutId); await searchIndex.clear() }
    }

    /// Cycles to the next saved account (the profile menu's Switch User).
    func switchToNextAccount() {
        let all = accounts.accounts
        guard all.count > 1, let i = all.firstIndex(where: { $0.id == session?.id }) else { return }
        switchAccount(all[(i + 1) % all.count].id)
    }

    func switchAccount(_ id: String) {
        session = accounts.switchTo(id)
        if !options.mock, (session?.server.allURLs.count ?? 0) > 1 {
            Task { _ = await self.resolveServerAddress() }
        }
    }

    /// The setting, or forced on for this launch only (-perfHUD/-benchmark;
    /// never saved, so a test run doesn't leave the HUD on afterwards).
    var showsPerformanceHUD: Bool { settings.showPerformanceHUD || options.perfHUD || options.benchmark }

    private func reportCapabilities(_ session: UserSession) {
        let profile = planner.deviceProfile()
        Task.detached { try? await session.client.reportCapabilities(deviceProfile: profile) }
    }

    /// Initial navigation stack for the Home tab from `-route`.
    var launchRoute: [Route] {
        guard let route = options.route else { return [] }
        if route == "queue" { return [.queue] }
        if route == "downloads" { return [.downloads] }
        let parts = route.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        switch parts[0] {
        case "item": return [.item(BaseItem(id: parts[1], name: nil, kind: .movie))]
        case "person": return [.person(Person(id: parts[1], name: nil))]
        case "library":
            var lib = BaseItem(id: parts[1], name: "Movies", kind: .collectionFolder)
            lib.collectionType = "movies"
            return [.library(lib)]
        case "shows":
            var lib = BaseItem(id: parts[1], name: "TV Shows", kind: .collectionFolder)
            lib.collectionType = "tvshows"
            return [.library(lib)]
        case "books":
            var lib = BaseItem(id: parts[1], name: "Audiobooks", kind: .collectionFolder)
            lib.collectionType = "books"
            return [.library(lib)]
        case "audiobook": return [.audiobook(parts[1])]
        case "music":
            var lib = BaseItem(id: parts[1], name: "Music", kind: .collectionFolder)
            lib.collectionType = "music"
            return [.library(lib)]
        case "album": return [.album(BaseItem(id: parts[1], name: nil, kind: .musicAlbum))]
        case "artist": return [.artist(BaseItem(id: parts[1], name: nil, kind: .musicArtist))]
        case "queue": return [.queue]
        case "settings": return [.settings(parts[1])]
        case "profile": return [.profile]
        case "new":                                       // new:episodes:<library id>
            let rest = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
            guard rest.count == 2, let kind = ArrivalKind(rawValue: rest[0]) else { return [] }
            return [.arrivals(ArrivalsSpec(kind: kind, libraryId: rest[1], title: kind.title))]
        case "grid":
            var q = ItemQuery(parentId: parts[1], includeItemTypes: [.movie])
            q.limit = 100
            return [.grid(GridSpec(title: "All Movies", query: q, library: "Movies"))]
        default: return []
        }
    }

    /// `bumper://play/<id>` plays it (resuming), `bumper://item/<id>` opens its page.
    func open(_ url: URL) {
        TraceFile.write("app", "open \(url.absoluteString)")
        guard let link = TopShelfSnapshot.Link(url), let client = session?.client else { return }
        Task {
            switch link {
            case .play(let id):
                if let item = try? await client.item(id: id) { play(item) }
            case .item(let id):
                if let item = try? await client.item(id: id) { pendingRoute = .item(item) }
            case .library(let id):
                if let library = try? await client.item(id: id) { pendingRoute = .library(library) }
            case .queue:
                pendingRoute = .queue
            case .search:
                pendingTab = "search"
            }
        }
    }

    /// The queue on every device of the account (Jellyfin keeps it). Not in
    /// mock runs: tests shouldn't depend on each other's plans.
    @ObservationIgnored private var queueSync: QueueSync?

    private func startQueueSync(_ session: UserSession) {
        queueSync?.stop()
        guard !options.mock || ProcessInfo.processInfo.arguments.contains("-syncQueue") else { queueSync = nil; return }
        let sync = QueueSync(store: queue, client: session.client)
        sync.start()
        queueSync = sync
        loadRemoved()
        Task { await syncContinueWatching() }
        listenToServer(session)
    }

    /// Back to the front: catch up with changes made on other devices.
    #if DEBUG
    /// `-downloadProbe [itemId]` (debug builds, a real server): downloads an
    /// item (default: the shortest episode) as the original, checks the file
    /// is video and opens, removes it; then the same as a Small transcode.
    /// Traces each step; leaves nothing behind.
    func probeDownloads() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-downloadProbe"), let session, let store = downloads else { return }
        let client = session.client
        let given = i + 1 < args.count && !args[i + 1].hasPrefix("-") ? args[i + 1] : nil
        var id = given
        if id == nil {
            // A real episode (sorting by length found a missing one, 0 KB): Next Up's shortest.
            let next = (try? await client.nextUp(limit: 20).items) ?? []
            id = next.filter { ($0.runTimeTicks ?? 0) > 0 }.min { ($0.runTimeTicks ?? 0) < ($1.runTimeTicks ?? 0) }?.id
        }
        guard let id, let item = try? await client.item(id: id) else { TraceFile.write("downloads", "probe: no item"); return }
        TraceFile.write("downloads", "probe: \(item.seriesName ?? "") \(item.name ?? id), \(item.runtime.map { Int($0.seconds) } ?? 0) s, source \(item.mediaSources?.first?.container ?? "?") \(item.mediaSources?.first?.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?")")
        let only = args.firstIndex(of: "-downloadProbeOnly").flatMap { args.indices.contains($0 + 1) ? DownloadPreset(rawValue: args[$0 + 1]) : nil }
        for preset in only.map({ [$0] }) ?? [DownloadPreset.original, .small] {
            store.remove([id])
            try? await Task.sleep(for: .milliseconds(300))
            let start = ContinuousClock.now
            store.download([item], client: client, accountId: session.account.id, quality: preset.quality)
            var record: DownloadRecord?
            for tick in 0..<1200 {                                // up to 10 minutes
                try? await Task.sleep(for: .milliseconds(500))
                record = store.record(id)
                if tick % 30 == 29, let r = record {
                    let done = r.pieces.filter { $0.file != nil }.count
                    TraceFile.write("downloads", "probe \(preset.rawValue): \(ByteCountFormatter.string(fromByteCount: r.received, countStyle: .file)) so far, \(done)/\(r.pieces.count) pieces, \(String(describing: r.state))")
                }
                if let r = record, r.isDone { break }
                if case .failed? = record?.state { break }
            }
            let secs = (ContinuousClock.now - start).components.seconds
            guard let r = record, r.isDone, let file = store.localFile(for: id) else {
                TraceFile.write("downloads", "probe \(preset.rawValue): FAILED after \(secs) s — \(String(describing: record?.state))")
                continue
            }
            let head = (try? FileHandle(forReadingFrom: file).read(upToCount: 12)) ?? Data()
            let kind = head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) ? "Matroska" : head.dropFirst(4).starts(with: Array("ftyp".utf8)) ? "MP4" : "unknown (\(head.map { String(format: "%02x", $0) }.joined()))"
            let asset = AVURLAsset(url: file)
            let playable = (try? await asset.load(.isPlayable)) ?? false
            let duration = (try? await asset.load(.duration)).map { Int($0.seconds) } ?? -1
            let size = r.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            let rate = r.size.map { Double($0) / max(1, Double(secs)) / 1_048_576 } ?? 0
            let plan = planner.localPlan(item: r.item, source: r.item.mediaSources?.first ?? item.mediaSources![0], file: file, startPosition: nil, audioIndex: nil, subtitleIndex: nil)
            TraceFile.write("downloads", "probe \(preset.rawValue): \(size) in \(secs) s (\(String(format: "%.1f", rate)) MB/s), \(r.pieces.count) piece(s), \(kind), AVFoundation playable \(playable), \(duration) s, plays in \(plan.engine.rawValue), subtitles \(r.subtitles?.count ?? 0)")
        }
        store.remove([id])
        TraceFile.write("downloads", "probe: done, removed")
    }

    /// `-subtitleProbe [itemId]` (debug builds): runs Find Subtitles' search
    /// and ranking for an item (default: the first one in progress) on the
    /// signed-in server and traces what comes back. Searches only; nothing
    /// is downloaded.
    func probeSubtitles() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-subtitleProbe"), let client = session?.client else { return }
        let given = i + 1 < args.count && !args[i + 1].hasPrefix("-") ? args[i + 1] : nil
        var fallback: String?
        if given == nil { fallback = try? await client.resumeItems(limit: 1).items.first?.id }
        guard let id = given ?? fallback, let item = try? await client.item(id: id),
              let source = item.mediaSources?.first else {
            TraceFile.write("subtitles", "probe: no item to try"); return
        }
        let video = (source.mediaStreams ?? []).first { $0.type == .video }
        let file = SubtitleFile(title: item.seriesName ?? item.name ?? "", year: item.productionYear,
                                season: item.kind == .episode ? item.parentIndexNumber : nil, episode: item.kind == .episode ? item.indexNumber : nil,
                                fileName: source.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? source.name,
                                fps: video?.realFrameRate ?? video?.averageFrameRate,
                                durationSeconds: item.runTimeTicks.map { Double($0) / Double(BaseItem.ticksPerSecond) })
        let language = PlayerController.preferredLanguage()
        TraceFile.write("subtitles", "probe: \(file.title) S\(file.season ?? 0)E\(file.episode ?? 0) [\(file.fileName ?? "?")] in \(language)")
        do {
            let found = try await client.remoteSubtitles(itemId: item.id, language: language)
            let (ranked, judgedBy) = await subtitleRanker.rank(found, for: file)
            TraceFile.write("subtitles", "probe: \(found.count) found, judged on \(judgedBy)")
            for f in ranked.prefix(5) { TraceFile.write("subtitles", "probe:   \(f.confidenceText)  \(f.name)  — \(f.reasons.joined(separator: "; "))") }
        } catch {
            TraceFile.write("subtitles", "probe: search failed: \(error)")
        }
    }
    #endif

    /// The server's news while signed in: a library changed (a new show, a
    /// film added) and the pages load again — once, a few seconds after a
    /// scan's burst of changes settles. A dropped connection opens again.
    @ObservationIgnored private var serverEvents: Task<Void, Never>?

    private func listenToServer(_ session: UserSession) {
        serverEvents?.cancel()
        guard !options.mock else { return }
        let client = session.client
        serverEvents = Task { [weak self] in
            var settle: Task<Void, Never>?
            var retry = 15.0
            while !Task.isCancelled {
                var connected = false
                for await change in client.serverChanges() {
                    let why: String
                    switch change {
                    case .connected: connected = true; TraceFile.write("server", "listening for changes"); continue
                    case .dropped(let reason): TraceFile.write("server", "stopped listening: \(reason)"); continue
                    case .library: why = "a library changed"
                    case .userData:
                        // Our own progress reports say this every few seconds
                        // while something plays: those wait for the end of it.
                        if self?.playback != nil { continue }
                        why = "something was watched elsewhere"
                    }
                    settle?.cancel()
                    settle = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled else { return }
                        TraceFile.write("server", "\(why): pages load again")
                        self?.contentChanges += 1
                    }
                }
                // Dropped (asleep, the server restarting): again in 15s. Refused
                // outright (a proxy without WebSockets): less and less often, to 5 min.
                retry = connected ? 15 : min(retry * 2, 300)
                try? await Task.sleep(for: .seconds(retry))
            }
        }
    }

    @ObservationIgnored private var lastForegroundRefresh: ContinuousClock.Instant = .now
    /// True while the app is in the background (`scenePhase == .background`).
    /// Video never plays or decodes in the background; music and audiobooks do.
    @ObservationIgnored var isBackgrounded = false

    func enterForeground() {
        isBackgrounded = false
        if standIns == nil && !options.mock { CrashSessionStore.shared.markForeground() }
        refreshFromOtherDevices()
    }

    /// Video is never allowed to run in the background (heavy decode/network
    /// perf hit and crashes when the OS suspends sockets). Music and audiobooks
    /// stay untouched and continue playing via the `audio` background mode.
    func enterBackground() {
        isBackgrounded = true
        if standIns == nil && !options.mock { CrashSessionStore.shared.markCleanBackground() }
        foregroundRefreshTask?.cancel()
        foregroundRefreshTask = nil
        releasePrepared()
        ThemeMusic.shared.stop()
        player?.pauseForBackground()
        if let floating = floatingPlayer, floating !== player {
            floating.pauseForBackground()
        }
    }

    /// Clean process termination (`Cmd+Q` on macOS, App Switcher quit on
    /// iOS/tvOS) often skips `scenePhase == .background`. Mark clean exit and
    /// flush removal of any live playback breadcrumb so normal quits aren't
    /// mistaken for crashes on next launch.
    func handleWillTerminate() {
        guard standIns == nil && !options.mock else { return }
        CrashSessionStore.shared.markCleanBackground()
        CrashSessionStore.shared.clearPlayback()
        CrashSessionStore.shared.flushIO()
    }

    /// Drops non-essential in-memory caches (leaving disk caches intact) under
    /// OS memory warnings or playback memory pressure.
    func purgeMemoryCaches() {
        releasePrepared()
        prewarmed.removeAll()
        ImagePipeline.shared.purgeMemory()
        ContentCache.shared.purgeMemory()
        DetailPrefetcher.shared.clear()
        player?.purgeMemoryCaches()
        if let floating = floatingPlayer, floating !== player {
            floating.purgeMemoryCaches()
        }
    }

    func handleMemoryWarning() {
        let mem = TraceFile.memoryFootprintMB().map { " (app \($0) MB)" } ?? ""
        TraceFile.write("memory", "system memory warning\(mem): flushing caches")
        purgeMemoryCaches()
    }

    func refreshFromOtherDevices() {
        // Skip duplicate launches (`.inactive → .active` right at start) and
        // rapid app-switcher bounces so Home doesn't fire a second full reload,
        // EXCEPT when Home is currently unreachable or the network path changed
        // while backgrounded.
        let forceResolve = homeNeedsRecovery || pendingNetworkChange
        guard forceResolve || ContinuousClock.now - lastForegroundRefresh >= .seconds(8) else { return }
        lastForegroundRefresh = .now
        pendingNetworkChange = false
        if !options.mock {
            guard let activeSession = session else {
                startCloudSignIn()
                return
            }
            foregroundRefreshTask?.cancel()
            foregroundRefreshTask = Task { @MainActor [weak self] in
                guard let self else { return }
                async let cloudCheck: Void = self.checkCloudSignIn()
                let resolution = await self.resolveServerAddress()
                await cloudCheck
                guard !Task.isCancelled, let current = self.session, current.id == activeSession.id else { return }
                if case .switched = resolution {
                    // `resolveServerAddress` already updated `session` and bumped `contentChanges`.
                } else {
                    self.contentChanges += 1
                }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await self.queueSync?.pull() }
                    group.addTask { await self.syncContinueWatching() }
                    if let outbox = self.outbox {
                        let client = current.client
                        group.addTask { await outbox.deliver(with: client) }
                    }
                    group.addTask { await self.refreshProfile() }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(6))
                        guard !Task.isCancelled else { return }
                        await self.refreshSearchIndex()
                    }
                }
            }
        } else {
            contentChanges += 1
            Task { await queueSync?.pull() }
            Task { await syncContinueWatching() }
            if let outbox, let client = session?.client { Task { await outbox.deliver(with: client) } }
            Task { await refreshProfile() }
            Task { await refreshSearchIndex() }
        }
    }

    /// The account's name and picture as the server has them now (it was
    /// only read at sign-in, so a new picture never showed).
    private func refreshProfile() async {
        guard let session, !options.mock, let user = try? await session.client.currentUser() else { return }
        guard accounts.updateProfile(session.account.id, name: user.name, imageTag: user.primaryImageTag),
              self.session?.id == session.id else { return }
        self.session = accounts.restoreActiveSession()
    }

    // MARK: Playback

    /// In or out of the Queue (the TV's too, while connected to one).
    func toggleQueue(_ item: BaseItem) {
        let adding = !queue.contains(item.id)
        queue.toggle(item)
        casting?.queue(item.id, adding)
    }

    /// Background: a show from a random episode (or this episode, or this
    /// film), on a loop, without marking anything watched.
    func playInBackground(_ item: BaseItem) {
        if let cast = casting {
            cast.play(item.id, false, true)
            return
        }
        guard let client = session?.client else { return }
        TraceFile.write("player", "background: \(item.name ?? item.id)")
        Task {
            var start = item
            if item.kind == .series, let eps = try? await client.episodes(seriesId: item.id, seasonId: nil).items, let pick = eps.randomElement() {
                start = pick
            }
            if audiobook != nil { stopAudiobook() }
            if music != nil { stopMusic() }
            playback = PlaybackRequest(item: start, resume: false, background: true)
        }
    }

    /// Start (or resume) a book and show its Now Playing screen.
    func listen(_ book: Audiobook, from start: Double? = nil) {
        guard let client = session?.client else { return }
        if let lib = libraries.first(where: { $0.collectionType == "books" }) { libraryUsage.record(lib.id, weight: LibraryUsage.playWeight) }
        if audiobook?.book.id == book.id, start == nil {
            showsAudiobook = true
            return
        }
        audiobook?.stop()
        if music != nil { stopMusic() }
        let player = AudiobookPlayer(book: book, client: client, settings: settings, sleepTimer: sleepTimer)
        audiobook = player
        player.start(at: start ?? book.resumePosition ?? 0)
        showsAudiobook = true
    }

    /// Play songs (an album, an artist's, a playlist's) from `start`.
    /// `shuffled` with no `start`: from a random one. Music stays on this
    /// device, as books do, when connected to a TV.
    func playMusic(_ songs: [BaseItem], start: Int? = nil, shuffled: Bool = false, from source: String?, show: Bool = true) {
        guard let client = session?.client, !songs.isEmpty else { return }
        if let lib = libraries.first(where: { $0.collectionType == "music" }) { libraryUsage.record(lib.id, weight: LibraryUsage.playWeight) }
        if audiobook != nil { stopAudiobook() }
        music?.stop()
        let player = MusicPlayer(queue: MusicQueue(songs, start: start, shuffled: shuffled), source: source, client: client, sleepTimer: sleepTimer, downloads: downloads)
        music = player
        player.start()
        if show { showsMusic = true }
    }

    /// Songs to play after the current one (or now, when nothing's playing).
    func playNext(_ songs: [BaseItem], from source: String?) {
        if let music { music.playNext(songs) } else { playMusic(songs, from: source, show: false) }
    }

    /// Songs to play after everything queued (or now, when nothing's playing).
    func addToQueue(_ songs: [BaseItem], from source: String?) {
        if let music { music.add(songs) } else { playMusic(songs, from: source, show: false) }
    }

    func stopMusic() {
        music?.stop()
        music = nil
        showsMusic = false
    }

    func stopAudiobook() {
        audiobook?.stop()
        audiobook = nil
        showsAudiobook = false
    }

    /// A book by id: from a loaded library, else from the server (a file, or
    /// a folder of files).
    func audiobook(id: String) async -> Audiobook? {
        if let book = audiobooks[id] { return book }
        guard let client = session?.client, let item = try? await client.item(id: id) else { return nil }
        if item.kind == .audioBook { return Audiobook.book(id: id, parts: [item]) }
        var q = ItemQuery(parentId: id, includeItemTypes: [.audioBook], sortBy: ["IndexNumber", "SortName"])
        q.fields = ItemField.card + [.chapters, .overview]
        guard let parts = try? await client.items(q).items, !parts.isEmpty else { return nil }
        let book = Audiobook.book(id: id, parts: parts)
        audiobooks[id] = book
        return book
    }

    /// The iPhone/iPad's link to an Apple TV: while connected, Play,
    /// Background and Queue go to the TV.
    @ObservationIgnored var cast: CastLink?

    /// Settings → Remote: the TV answers phones (only the TV: a phone or Mac
    /// advertising itself showed up in the phone's list of TVs); a phone
    /// looks for TVs.
    func applyRemoteSetting() {
        let on = settings.allowRemote
        if Platform.isTV { on ? companion.start() : companion.stop() }
        cast?.enabled = on
    }

    /// Connected to a TV: what's played goes there (books stay on the phone).
    private var casting: CastLink? { cast?.isConnected == true ? cast : nil }

    /// `sequence`: what plays after it, in turn (a playlist's rest).
    func play(_ item: BaseItem, resume: Bool = true, mediaSourceId: String? = nil, audioIndex: Int? = nil, subtitleIndex: Int? = nil,
              sequence: [BaseItem] = []) {
        clearedResume.remove(item.id)
        if removedFromContinueWatching.removeValue(forKey: item.id) != nil { saveRemoved() }
        if let cast = casting {
            TraceFile.write("cast", "play \(item.name ?? item.id) on \(cast.connectedTo ?? "?")")
            libraryUsage.recordPlay(item, libraries: libraries)
            cast.play(item.id, resume, false)
            return
        }
        if audiobook != nil { stopAudiobook() }             // one thing plays at a time
        if music != nil { stopMusic() }
        libraryUsage.recordPlay(item, libraries: libraries)
        playback = PlaybackRequest(item: item, resume: resume, mediaSourceId: mediaSourceId, audioIndex: audioIndex, subtitleIndex: subtitleIndex,
                                   sequence: sequence)
    }

    /// Fires PlaybackInfo as soon as a Play button *gets focus*, so by the time
    /// the user clicks, the server round trip is already done. Plans are reused
    /// for 60 s.
    func prewarm(_ item: BaseItem) {
        // A downloaded item plays from its file: nothing to ask the server.
        guard let session, item.kind.isPlayable, downloads?.localFile(for: item.id) == nil else { return }
        if let existing = prewarmed[item.id], existing.1.duration(to: .now) < .seconds(60) { return }
        let planner = planner
        let start = item.resumePosition
        let task = Task {
            try await MetadataTraffic.asBackground {
                try await planner.plan(item: item, client: session.client, startPosition: start)
            }
        }
        prewarmed[item.id] = (task, .now)
    }

    // MARK: Prepared playback

    /// One item opened and buffered ahead of the press, paused on its first
    /// frame: Play then just starts it.
    @ObservationIgnored private var prepared: (itemId: String, plan: PlaybackPlan, engine: any PlayerEngine)?
    @ObservationIgnored private var preparing: (itemId: String, task: Task<Void, Never>)?

    func makeEngine(_ kind: EngineKind) -> any PlayerEngine {
        if let standIn = standIns?.engine { return standIn(kind) }
        return switch kind {
        case .native: NativeEngine()
        case .vlc: VLCEngine(subtitleStyle: VLCSubtitleStyle(settings.subtitleStyle, scale: settings.subtitleScale, font: settings.subtitleFont))
        }
    }

    /// The detail page's Play button has focus — the strongest "about to
    /// press Play" signal there is. Plans that one item and, if it's a VLCKit
    /// item, opens and buffers it.
    func prepare(_ item: BaseItem) {
        guard !options.noPrepare, item.kind.isPlayable, playback == nil, floatingPlayer == nil, downloads?.localFile(for: item.id) == nil,
              prepared?.itemId != item.id, preparing?.itemId != item.id else { return }
        releasePrepared()
        prewarm(item)
        guard let planTask = prewarmed[item.id]?.0 else { return }
        let id = item.id
        let task = Task { [weak self] in
            guard let plan = try? await planTask.value, let self, !Task.isCancelled else { return }
            // Measured on an Apple TV 4K: preparing makes VLCKit start in
            // ~0.18 s instead of 0.3–0.7 s on LAN; AVPlayer starts in ~0.45 s
            // either way, and over remote links pre-opening a paused VLC stream
            // burns WAN bandwidth and risks :start-paused stalls before Play is
            // even pressed (prewarmed PlaybackInfo is already cached above).
            guard plan.engine == .vlc, plan.url.isOnLocalNetwork else { self.preparing = nil; return }
            Self.ensureVideoAudioSession()
            let engine = self.makeEngine(plan.engine)
            do { try await engine.load(plan, autoplay: false) } catch { engine.stop(); return }
            guard !Task.isCancelled, self.preparing?.itemId == id else { engine.stop(); return }
            self.prepared = (id, plan, engine)
            self.preparing = nil
            TraceFile.write("app", "prepared \(id) on \(plan.engine.rawValue)")
            try? await Task.sleep(for: .seconds(60))          // never hold a paused stream for long
            if self.prepared?.itemId == id, self.playback == nil { self.releasePrepared() }
        }
        preparing = (id, task)
    }

    func releasePrepared() {
        preparing?.task.cancel()
        preparing = nil
        prepared?.engine.stop()
        prepared = nil
    }

    /// The prepared backend for this request, if it's the same item with no
    /// track/version overrides (waits if preparation is still in flight).
    func takePrepared(for request: PlaybackRequest) async -> (plan: PlaybackPlan, engine: any PlayerEngine)? {
        guard request.resume, request.mediaSourceId == nil, request.audioIndex == nil, request.subtitleIndex == nil else { return nil }
        if let inFlight = preparing, inFlight.itemId == request.item.id { await inFlight.task.value }
        guard let p = prepared, p.itemId == request.item.id else { return nil }
        prepared = nil
        return (p.plan, p.engine)
    }

    func takePrewarmedPlan(for request: PlaybackRequest) -> Task<PlaybackPlan, any Error>? {
        guard request.resume, request.mediaSourceId == nil, request.audioIndex == nil, request.subtitleIndex == nil,
              let entry = prewarmed.removeValue(forKey: request.item.id), entry.1.duration(to: .now) < .seconds(60) else { return nil }
        return entry.0
    }
}

/// Deterministic in-memory CloudKit sign-in store used only when launching
/// UI tests with `-mock -mockOnboarding -mockCloudSignIn`.
private actor MockLaunchCloudSignIns: CloudSignInStore {
    private var entries: [CloudSignIn]
    private(set) var lastError: String?

    init(entry: CloudSignIn) { self.entries = [entry] }

    func load() async -> [CloudSignIn]? { entries }

    @discardableResult
    func upsert(_ entry: CloudSignIn) async -> Bool {
        entries = [entry] + entries.filter { $0.key != entry.key }
        return true
    }

    @discardableResult
    func remove(serverId: String, userId: String) async -> Bool {
        entries.removeAll { $0.key == "\(serverId):\(userId)" }
        return true
    }
}

#if os(macOS)
@testable import AppFeatures
import AppCore
import DesignSystem
import Foundation
@testable import JellyfinAPI
import JellyfinMocks
import SwiftUI
import Synchronization
import Testing

extension OnScreen {
    /// Entry-point state-machine explorer: mounts the REAL `RootView()` across
    /// the Cartesian product of installation states, CloudKit sign-in states,
    /// network faults, and user interruptions, asserting three deterministic
    /// invariants on every cell:
    ///   1. Convergence (zero state oscillation — never flashes back and forth)
    ///   2. Bounded I/O (zero retry storms / `cloud.load()` called once on launch)
    ///   3. Actionable UI (every settled or in-flight state has an escape hatch)
    @Suite("RootView launch-state matrix")
    struct RootLaunchMatrixTests {
        enum RootMode: Equatable, CustomStringConvertible {
            case onboarding
            case cloudSignIn(String)
            case main(String)

            var description: String {
                switch self {
                case .onboarding: "onboarding"
                case .cloudSignIn(let who): "cloudSignIn(\(who))"
                case .main(let id): "main(\(id))"
                }
            }
        }

        /// Continuously records distinct `RootMode` transitions while a test runs
        /// so any transient flash/oscillation (e.g. `onboarding -> cloudSignIn ->
        /// onboarding -> cloudSignIn`) is caught deterministically.
        @MainActor
        final class TransitionRecorder {
            private(set) var history: [RootMode] = []
            private var task: Task<Void, Never>?

            init(app: AppModel) {
                record(Self.mode(of: app))
                task = Task { @MainActor [weak self, weak app] in
                    while !Task.isCancelled, let self, let app {
                        self.record(Self.mode(of: app))
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }
            }

            func stop(app: AppModel) {
                record(Self.mode(of: app))
                task?.cancel()
                task = nil
            }

            private func record(_ mode: RootMode) {
                if history.last != mode { history.append(mode) }
            }

            static func mode(of app: AppModel) -> RootMode {
                if let session = app.session { return .main(session.id) }
                if let who = app.cloudSignIn { return .cloudSignIn(who) }
                return .onboarding
            }

            /// Asserts that no state was exited and re-entered (no oscillation).
            func expectNoOscillation(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) {
                var seen: Set<String> = []
                for mode in history {
                    let key = mode.description
                    #expect(!seen.contains(key),
                            "RootView oscillated across modes: \(history.map(\.description).joined(separator: " -> "))",
                            sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
                    seen.insert(key)
                }
            }
        }

        actor MatrixCloudStore: CloudSignInStore {
            var entries: [CloudSignIn]
            var offline: Bool
            var removeDelay: Duration
            nonisolated let loads = Atomic<Int>(0)
            private(set) var lastError: String?

            init(_ entries: [CloudSignIn] = [], offline: Bool = false, removeDelay: Duration = .zero) {
                self.entries = entries
                self.offline = offline
                self.removeDelay = removeDelay
            }

            func setEntries(_ next: [CloudSignIn]) { entries = next }

            func load() async -> [CloudSignIn]? {
                loads.add(1, ordering: .relaxed)
                if offline { lastError = "offline"; return nil }
                lastError = nil
                return entries
            }

            @discardableResult
            func upsert(_ entry: CloudSignIn) async -> Bool {
                if offline { lastError = "offline"; return false }
                entries = [entry] + entries.filter { $0.key != entry.key }
                return true
            }

            @discardableResult
            func remove(serverId: String, userId: String) async -> Bool {
                if removeDelay > .zero { try? await Task.sleep(for: removeDelay) }
                entries.removeAll { $0.key == "\(serverId):\(userId)" }
                return true
            }
        }

        private static func cloudEntry(url: URL = MockJellyfinProtocol.baseURL, alternates: [URL] = []) -> CloudSignIn {
            CloudSignIn(
                server: ServerRecord(id: "mock-server", name: "Home Jellyfin", url: url, version: "10.11.11", alternateURLs: alternates),
                account: AccountRecord(serverId: "mock-server", userId: MockJellyfinProtocol.userId, userName: "Alex", imageTag: nil),
                token: MockJellyfinProtocol.token
            )
        }

        @Test func freshInstallEmptyCloudSettlesOnOnboarding() async throws {
            let cloud = MatrixCloudStore([])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("cloud checked") { cloud.loads.load(ordering: .relaxed) >= 1 }
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(150))
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
            #expect(screen.app.session == nil && screen.app.cloudSignIn == nil)
        }

        @Test func freshInstallCloudOfflineErrorSettlesOnOnboarding() async throws {
            let cloud = MatrixCloudStore([], offline: true)
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("cloud checked") { cloud.loads.load(ordering: .relaxed) >= 1 }
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(150))
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test func freshInstallCloudQuickConnectConvergesToMain() async throws {
            let cloud = MatrixCloudStore([Self.cloudEntry()])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("signed in from cloud") {
                screen.app.session != nil && screen.app.cloudSignIn == nil
            }
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test func freshInstallCloudSharedTokenFallbackConvergesToMain() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry()])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.path.contains("QuickConnect") == true ? .serverError(500) : nil }
                    }
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("adopted shared token") {
                screen.app.session != nil && screen.app.cloudSignIn == nil
            }
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(screen.app.session?.account.userName == "Alex")
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test func freshInstallCloudMultiAddressDeadLANFailsOverToRemote() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry(url: MockJellyfinProtocol.baseURL, alternates: [MockJellyfinProtocol.remoteBaseURL])])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("signed in on remote alternate") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL && screen.app.cloudSignIn == nil
            }
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test(arguments: [
            MockJellyfinProtocol.Fault.offline,
            MockJellyfinProtocol.Fault.unauthorized,
            MockJellyfinProtocol.Fault.htmlProxyError(502),
        ])
        func freshInstallCloudUnreachableOrFailingServerNeverOscillates(fault: MockJellyfinProtocol.Fault) async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry()])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in fault } }
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("cloud attempted") { cloud.loads.load(ordering: .relaxed) >= 1 }
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(200))

            // Foreground bounce must NOT re-flash cloudSignIn for the exact same failing entry.
            screen.app.startCloudSignIn()
            try await Task.sleep(for: .milliseconds(150))
            recorder.stop(app: screen.app)

            // At most onboarding -> cloudSignIn -> onboarding (never back into cloudSignIn).
            let cloudVisits = recorder.history.filter {
                if case .cloudSignIn = $0 { return true }
                return false
            }.count
            #expect(cloudVisits <= 1, "cloudSignIn flashed \(cloudVisits) times: \(recorder.history)")
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }

        @Test func freshInstallCloudUpdatedWithRemoteURLRecoversOnForeground() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry(url: MockJellyfinProtocol.baseURL)])
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    app.accounts.cloud = cloud
                }()
                RootView()
            }

            // First attempt fails cleanly because only the dead LAN URL is in CloudKit.
            try await screen.waitUntil("first attempt finished") {
                cloud.loads.load(ordering: .relaxed) >= 1 && screen.app.cloudSignIn == nil
            }
            try await screen.wait(for: "onboarding.address")

            // Another device adds the remote URL to CloudKit -> foreground retry must now succeed.
            await cloud.setEntries([Self.cloudEntry(url: MockJellyfinProtocol.baseURL, alternates: [MockJellyfinProtocol.remoteBaseURL])])
            screen.app.startCloudSignIn()
            try await screen.waitUntil("recovered on remote URL") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL && screen.app.cloudSignIn == nil
            }
        }

        @Test func freshInstallCloudCancelEscapesCleanlyToOnboarding() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry()])
            var recorder: TransitionRecorder!
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.path.contains("QuickConnect") == true ? .delayed(.seconds(2)) : nil }
                    }
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.wait(for: "onboarding.cloudSignIn.cancel")
            try await screen.press("onboarding.cloudSignIn.cancel")
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(250))
            recorder.stop(app: screen.app)
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }

        @Test func returningSessionDeadLANFailsOverThroughRootView() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            var recorder: TransitionRecorder!
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    if let id = app.session?.server.id {
                        app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                    }
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.waitUntil("switched to remote") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL
            }
            try await screen.wait(for: "collection.resume")
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(!recorder.history.contains(.onboarding))
        }

        @Test func returningSessionExpiredShowsRecoveryThroughRootView() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            var recorder: TransitionRecorder!
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .unauthorized } }
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.wait(for: "home.signInAgain")
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(screen.text("Session Expired") != nil)
        }

        @Test func signOutWithDelayedCloudRemovalNeverBouncesBackToCloudSignIn() async throws {
            let cloud = MatrixCloudStore([Self.cloudEntry()], removeDelay: .seconds(1))
            var recorder: TransitionRecorder!
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    app.accounts.cloud = cloud
                    recorder = TransitionRecorder(app: app)
                }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            #expect(screen.app.session != nil)
            screen.app.signOut()
            try await screen.wait(for: "onboarding.address")
            screen.app.startCloudSignIn()
            try await Task.sleep(for: .milliseconds(200))
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }

        @Test func usedBeforeServerInOnboardingFailsOverFromDeadLANToRemote() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    // Saved server's primary URL is the dead LAN host, with working remote alternate.
                    app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: "mock-server", makeActive: false)
                }()
                RootView()
            }

            try await screen.wait(for: "onboarding.server.mock-server")
            try await screen.press("onboarding.server.mock-server")
            // Must resolve to remoteBaseURL and enter SignInView without timing out on the dead LAN IP.
            try await screen.wait(for: "onboarding.signIn")
            #expect(screen.app.accounts.servers.first(where: { $0.id == "mock-server" })?.url == MockJellyfinProtocol.remoteBaseURL)
        }

        /// Reproduces the 0.9.2 warm-cache Home regression: when `views-<id>` is
        /// already cached (every returning launch on tvOS/iOS/macOS) and the active
        /// LAN URL is unreachable while a remote alternate works, Home MUST fail
        /// over to remote and render real content — NEVER silently swallow errors
        /// and display "Your Libraries Are Empty".
        @Test func warmViewsCacheWithDeadLANFailsOverToRemoteAndRendersHome() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            // Pre-populate cached views AND cached home for the mock account as a returning launch has.
            let accountId = "mock-server:\(MockJellyfinProtocol.userId)"
            let cachedViews = [
                BaseItem(id: MockCatalog.moviesViewId, name: "Movies", kind: .collectionFolder),
                BaseItem(id: MockCatalog.showsViewId, name: "TV Shows", kind: .collectionFolder),
            ]
            await ContentCache.shared.setScope(accountId)
            await ContentCache.shared.store(cachedViews, for: "views-\(accountId)")

            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    // Simulate MainTabView having hydrated `app.libraries` from disk cache before HomeView runs.
                    app.libraries = cachedViews
                    if let id = app.session?.server.id {
                        app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                    }
                }()
                RootView()
            }

            try await screen.waitUntil("failed over to remote with warm views cache") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL
            }
            try await screen.wait(for: "collection.resume")
            #expect(screen.text("Your Libraries Are Empty") == nil)
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        /// Reproduces the 0.9.2 warm-cache 401 regression: when `views-<id>` is
        /// cached and the server returns 401 Unauthorized, Home MUST surface
        /// "Session Expired" + "Sign In Again" with NO permanent loading skeletons
        /// and NEVER display "Your Libraries Are Empty".
        @Test func warmViewsCacheWith401ShowsSessionExpiredWithoutSkeletons() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let accountId = "mock-server:\(MockJellyfinProtocol.userId)"
            let cachedViews = [
                BaseItem(id: MockCatalog.moviesViewId, name: "Movies", kind: .collectionFolder),
            ]
            await ContentCache.shared.setScope(accountId)
            await ContentCache.shared.store(cachedViews, for: "views-\(accountId)")

            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    app.libraries = cachedViews
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .unauthorized } }
                }()
                RootView()
            }

            try await screen.wait(for: "home.signInAgain")
            #expect(screen.text("Session Expired") != nil)
            #expect(screen.text("Discover") == nil, "skeleton Discover section must not remain rendered above Session Expired")
            #expect(screen.text("Your Libraries Are Empty") == nil)
        }

        /// Reproduces the 0.9.2 warm-cache offline regression: when `views-<id>` is
        /// cached and the single saved address is offline, Home MUST surface
        /// "Can't Reach Your Server" with recovery buttons — NEVER "Your Libraries Are Empty".
        @Test func warmViewsCacheWithOfflineServerShowsRecoveryNotEmptyLibraries() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let accountId = "mock-server:\(MockJellyfinProtocol.userId)"
            let cachedViews = [
                BaseItem(id: MockCatalog.moviesViewId, name: "Movies", kind: .collectionFolder),
            ]
            await ContentCache.shared.setScope(accountId)
            await ContentCache.shared.store(cachedViews, for: "views-\(accountId)")

            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    app.libraries = cachedViews
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .offline } }
                }()
                RootView()
            }

            try await screen.wait(for: "home.addAddress")
            #expect(screen.text("Can’t Reach Your Server") != nil)
            #expect(screen.text("Your Libraries Are Empty") == nil)
        }

        /// Verifies that when CloudKit delivers a remote alternate URL after launch
        /// (`checkCloudSignIn -> shareActive`), Home automatically fails over and
        /// renders content instead of staying stuck on an unreachable error screen.
        @Test func lateCloudKitRemoteAddressTriggersAutomaticHomeRecovery() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = MatrixCloudStore([Self.cloudEntry(url: MockJellyfinProtocol.baseURL, alternates: [MockJellyfinProtocol.remoteBaseURL])])
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    app.accounts.cloud = cloud
                }()
                RootView()
            }

            // Initially only the dead LAN URL is known locally; Home surfaces Add Remote Address.
            try await screen.wait(for: "home.addAddress")
            // Now iCloud sync completes and merges the remote URL from another device.
            await screen.app.checkCloudSignIn()
            // Must proactively fail over to remote and load Home content!
            try await screen.waitUntil("recovered via CloudKit remote URL") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL
            }
            try await screen.wait(for: "collection.resume")
        }

        /// Verifies cold launch against the real `RootView` renders actual Home
        /// content (Continue Watching + Discover) and never stays on skeletons.
        @Test func coldLaunchThroughRootViewRendersHomeFeedContent() async throws {
            await ContentCache.shared.removeAll()
            var recorder: TransitionRecorder!
            let screen = Screen([], size: Screen.wide) { app in
                let _ = { recorder = TransitionRecorder(app: app) }()
                RootView()
            }
            defer { recorder.stop(app: screen.app) }

            try await screen.wait(for: "collection.resume")
            try await screen.wait(for: "home.discover")
            recorder.stop(app: screen.app)
            recorder.expectNoOscillation()
            #expect(screen.text("Your Libraries Are Empty") == nil)
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        /// Verifies concurrent `resolveServerAddress()` callers coalesce onto
        /// the single in-flight probe instead of returning `.keptCurrent` early.
        @Test func concurrentResolveServerAddressCoalescesWithoutDroppingCallers() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in
                            if req.url?.host == MockJellyfinProtocol.host { return .offline }
                            return .delayed(.milliseconds(150))
                        }
                    }
                    if let id = app.session?.server.id {
                        app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                    }
                }()
                Color.clear
            }

            async let r1 = screen.app.resolveServerAddress()
            async let r2 = screen.app.resolveServerAddress()
            let (a, b) = await (r1, r2)
            #expect(a == .switched(MockJellyfinProtocol.remoteBaseURL))
            #expect(b == .switched(MockJellyfinProtocol.remoteBaseURL))
        }

        /// Verifies that when Home fails on cold launch (e.g. while macOS/iOS
        /// Local Network permission prompt is up), granting permission and
        /// returning to foreground within < 8 s bypasses the debounce and
        /// immediately loads Home content.
        @Test func homeNeedsRecoveryBypassesForegroundDebounceAndRecoversHome() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .offline } }
                }()
                RootView()
            }

            try await screen.wait(for: "home.addAddress")
            #expect(screen.app.homeNeedsRecovery == true)

            // Simulate user clicking Allow on Local Network prompt 1 s after launch.
            MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil }
            screen.app.enterForeground()

            try await screen.wait(for: "collection.resume")
            #expect(screen.app.homeNeedsRecovery == false)
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        /// Reproduces Kristian's real server failure where `/UserViews` takes
        /// >15 s (or hangs) while `/UserItems/Resume` and `/Shows/NextUp`
        /// answer quickly: Home MUST render Continue Watching within < 2 s,
        /// fire at most ONE `/UserViews` request (single-flight), and never
        /// show "Can't Reach Your Server".
        @Test func slowOrHangingUserViewsDoesNotBlockHomePhase1() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            let userViewsHits = Mutex<Int>(0)
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let start = ContinuousClock.now
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in
                            let path = req.url?.path ?? ""
                            if path.hasSuffix("/UserViews") {
                                userViewsHits.withLock { $0 += 1 }
                                return .delayed(.seconds(10))
                            }
                            return nil
                        }
                    }
                }()
                RootView()
            }

            try await screen.wait(for: "collection.resume", timeout: .milliseconds(2500))
            let elapsed = start.duration(to: .now)
            #expect(elapsed < .seconds(2), "Home Phase 1 blocked on slow /UserViews (\(elapsed))")
            #expect(userViewsHits.withLock { $0 } <= 1, "Expected single-flight /UserViews (got \(userViewsHits.withLock { $0 }))")
            #expect(screen.text("Can’t Reach Your Server") == nil)
            #expect(screen.text("Your Libraries Are Empty") == nil)
        }

        /// Reproduces an away-from-home device whose saved LAN address silently
        /// blackholes packets (no ECONNREFUSED) while its remote address is
        /// healthy: Home MUST fail over to remote and render within < 3.5 s
        /// instead of waiting out the 15 s URLSession request timeout.
        @Test func blackholedLANWithFastRemoteFailsOverWithinTimeBudget() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let start = ContinuousClock.now
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in
                            // Local LAN hangs like a blackholed private IP away from home.
                            if req.url?.host == MockJellyfinProtocol.host {
                                return .delayed(.seconds(25))
                            }
                            // Remote Cloudflare Tunnel answers in ~80 ms.
                            return .delayed(.milliseconds(80))
                        }
                    }
                    if let id = app.session?.server.id {
                        app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                    }
                    Task { _ = await app.resolveServerAddress() }
                }()
                RootView()
            }

            try await screen.wait(for: "collection.resume", timeout: .seconds(4))
            let elapsed = start.duration(to: .now)
            #expect(elapsed < .seconds(3.5), "Failover from blackholed LAN exceeded 3.5 s time budget (\(elapsed))")
            #expect(screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL)
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        /// Verifies cold Home launch fires at most ONE `/UserViews` request
        /// (no duplicate MainTabView + HomeView stampede) and ZERO per-genre
        /// `limit=0&genres=...` COUNT(*) queries against SQLite.
        @Test func homeLaunchFiresSingleUserViewsAndZeroGenreCountStorm() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            let userViewsHits = Mutex<Int>(0)
            let genreCountHits = Mutex<Int>(0)
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in
                            let path = req.url?.path ?? ""
                            let query = req.url?.query ?? ""
                            if path.hasSuffix("/UserViews") {
                                userViewsHits.withLock { $0 += 1 }
                            } else if path.hasSuffix("/Items"), query.contains("limit=0"), query.contains("genres=") {
                                genreCountHits.withLock { $0 += 1 }
                            }
                            return nil
                        }
                    }
                }()
                RootView()
            }

            try await screen.wait(for: "collection.resume")
            try await screen.wait(for: "home.discover")
            try await Task.sleep(for: .milliseconds(300))
            #expect(userViewsHits.withLock { $0 } == 1, "Duplicate /UserViews requests fired on launch (\(userViewsHits.withLock { $0 }))")
            #expect(genreCountHits.withLock { $0 } == 0, "Genre COUNT(*) query storm fired on launch (\(genreCountHits.withLock { $0 }))")
        }
    }
}
#endif

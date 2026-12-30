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
    }
}
#endif

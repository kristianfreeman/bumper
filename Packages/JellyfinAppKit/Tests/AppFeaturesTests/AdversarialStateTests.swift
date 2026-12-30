#if os(macOS)
@testable import AppFeatures
import AppCore
import DesignSystem
import Foundation
@testable import JellyfinAPI
import JellyfinMocks
import PlaybackCore
import SwiftUI
import Synchronization
import Testing

extension OnScreen {
    /// Exercises real screens under unhappy, transition, and multi-user states
    /// so dead ends, false-positive OS permission errors, and cross-account
    /// leaks are caught automatically before shipping.
    @Suite("Adversarial states")
    struct AdversarialStates {
        @Test func lanUnreachableWithRemoteAlternateFailsOverSilentlyToHome() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }

            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                    }
                    // Server is currently pointed at the dead LAN host, with a working remote alternate.
                    if let id = app.session?.server.id {
                        app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                    }
                }()
                RoutedStack { HomeView() }
            }

            // Home should silently fail over to remote and render content with zero error screen.
            try await screen.waitUntil("switched to remote") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL
            }
            try await screen.wait(for: "collection.resume")
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        @Test func lanUnreachableSingleAddressShowsActionableAddRemoteRecovery() async throws {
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
                RoutedStack { HomeView() }
            }

            // Must surface Add Remote Address so the user is never stuck in a dead end.
            try await screen.wait(for: "home.addAddress")
            #expect(screen.text("Can’t Reach Your Server") != nil)
        }

        @Test func expiredSessionShowsSignInAgainNotUnreachable() async throws {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }

            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .unauthorized } }
                }()
                RoutedStack { HomeView() }
            }

            try await screen.wait(for: "home.signInAgain")
            #expect(screen.text("Session Expired") != nil)
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }

        @Test func switchingAccountsUpdatesRenderedThemeAndUserWithoutLeakage() async throws {
            let screen = Screen([], size: Screen.wide) { app in
                let _ = {
                    let server = app.session!.server
                    app.themes.select(.abyss)

                    let pat = AuthenticationResult(
                        user: UserDto(id: "pat-user", name: "Pat"),
                        accessToken: "pat-token",
                        serverId: server.id
                    )
                    let patSession = app.accounts.signIn(server: server, result: pat)
                    app.didSignIn(patSession)
                    app.themes.select(.ember)
                }()
                RoutedStack { SettingsView() }
            }

            #expect(screen.app.session?.account.userName == "Pat")
            #expect(screen.app.themes.theme.id == "ember")
            try await screen.wait(for: "settings.addAccount")
            try await screen.wait(for: "settings.serverAddresses")

            // Switch back to the original mock user: theme and account identity must restore cleanly.
            let originalId = try #require(screen.app.accounts.accounts.first { $0.userId == MockJellyfinProtocol.userId }?.id)
            screen.app.switchAccount(originalId)
            #expect(screen.app.session?.account.userId == MockJellyfinProtocol.userId)
            #expect(screen.app.themes.theme.id == "abyss")
        }

        @Test func playerFailureStateAlwaysRendersCloseRecoveryAction() async throws {
            struct UnplayableFile: Error, LocalizedError {
                var errorDescription: String? { "Corrupt media container" }
            }
            let screen = Screen.player([], size: Screen.wide)
            screen.nextEngine = { $0.failLoadWith = UnplayableFile() }

            let item = try await #require(screen.app.session?.client).item(id: "media-1")
            screen.app.play(item, resume: false)

            try await screen.wait(for: "player.error.close")
            #expect(screen.text("Can’t Play This") != nil)
            try await screen.press("player.error.close")
            try await screen.waitUntil("player dismissed") { screen.app.playback == nil }
        }

        /// Deterministic CloudSignInStore for real-RootView cloud sign-in tests.
        actor FakeCloudSignIns: CloudSignInStore {
            var entries: [CloudSignIn]
            var loadDelay: Duration = .zero
            var removeDelay: Duration = .zero
            nonisolated let loads = Atomic<Int>(0)
            private(set) var lastError: String?

            init(_ entries: [CloudSignIn], removeDelay: Duration = .zero) {
                self.entries = entries
                self.removeDelay = removeDelay
            }

            func load() async -> [CloudSignIn]? {
                loads.add(1, ordering: .relaxed)
                if loadDelay > .zero { try? await Task.sleep(for: loadDelay) }
                return entries
            }

            @discardableResult
            func upsert(_ entry: CloudSignIn) async -> Bool {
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

        private static func sampleCloudEntry() -> CloudSignIn {
            CloudSignIn(
                server: ServerRecord(id: "mock-server", name: "Home Jellyfin", url: MockJellyfinProtocol.baseURL, version: "10.11.11"),
                account: AccountRecord(serverId: "mock-server", userId: MockJellyfinProtocol.userId, userName: "Alex", imageTag: nil),
                token: MockJellyfinProtocol.token
            )
        }

        @Test func cloudSignInOnNewDeviceCompletesWithoutLooping() async throws {
            let cloud = FakeCloudSignIns([Self.sampleCloudEntry()])
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = { app.accounts.cloud = cloud }()
                RootView()
            }

            // RootView must sign in cleanly without cancelling its own task in a loop.
            try await screen.waitUntil("signed in from cloud") {
                screen.app.session != nil && screen.app.cloudSignIn == nil
            }
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test func cloudSignInFallsBackToSharedTokenWhenQuickConnectUnavailable() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = FakeCloudSignIns([Self.sampleCloudEntry()])
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.path.contains("QuickConnect") == true ? .serverError(500) : nil }
                    }
                    app.accounts.cloud = cloud
                }()
                RootView()
            }

            try await screen.waitUntil("adopted shared cloud token") {
                screen.app.session != nil && screen.app.cloudSignIn == nil
            }
            #expect(screen.app.session?.account.userName == "Alex")
            #expect(cloud.loads.load(ordering: .relaxed) == 1)
        }

        @Test func cloudSignInUnreachableServerDoesNotLoopAndSettlesOnOnboarding() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = FakeCloudSignIns([Self.sampleCloudEntry()])
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { _ in .offline }
                    }
                    app.accounts.cloud = cloud
                }()
                RootView()
            }

            // Should attempt once, bail cleanly on unreachable server, and stay on onboarding without flashing.
            try await screen.waitUntil("cloud sign-in attempted") { cloud.loads.load(ordering: .relaxed) >= 1 }
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(250))
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
            #expect(cloud.loads.load(ordering: .relaxed) == 1)

            // Re-triggering (e.g. foreground bounce) must not re-flash the same failing entry.
            screen.app.startCloudSignIn()
            try await Task.sleep(for: .milliseconds(150))
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }

        @Test func cloudSignInCanBeCancelledToSignInManually() async throws {
            var deviceId = ""
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            let cloud = FakeCloudSignIns([Self.sampleCloudEntry()])
            let screen = Screen(["-mockOnboarding"], size: Screen.wide) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    // Hold Quick Connect long enough for the user to tap "Sign In Manually".
                    MockJellyfinProtocol.faultsByDeviceId.withLock {
                        $0[deviceId] = { req in req.url?.path.contains("QuickConnect") == true ? .delayed(.seconds(2)) : nil }
                    }
                    app.accounts.cloud = cloud
                }()
                RootView()
            }

            try await screen.wait(for: "onboarding.cloudSignIn.cancel")
            try await screen.press("onboarding.cloudSignIn.cancel")
            try await screen.wait(for: "onboarding.address")
            try await Task.sleep(for: .milliseconds(250))
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }

        @Test func signOutDoesNotBounceBackIntoCloudSignInWhileCloudRemovalIsPending() async throws {
            let cloud = FakeCloudSignIns([Self.sampleCloudEntry()], removeDelay: .seconds(1))
            let screen = Screen([], size: Screen.wide) { app in
                let _ = { app.accounts.cloud = cloud }()
                RootView()
            }

            #expect(screen.app.session != nil)
            screen.app.signOut()
            try await screen.wait(for: "onboarding.address")
            // Even if a foreground check triggers before cloud.remove completes, never bounce back.
            screen.app.startCloudSignIn()
            try await Task.sleep(for: .milliseconds(200))
            #expect(screen.app.cloudSignIn == nil)
            #expect(screen.app.session == nil)
        }
    }
}
#endif

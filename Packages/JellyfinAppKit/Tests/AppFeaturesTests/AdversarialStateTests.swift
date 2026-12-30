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
            await ContentCache.shared.removeScope("mock-server:\(MockJellyfinProtocol.userId)")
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
    }
}
#endif

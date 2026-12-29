import Foundation
@testable import AppCore
@testable import JellyfinAPI
import Testing

@MainActor
@Suite("Profile isolation")
struct ProfileIsolationTests {
    @Test func settingsIsolateUserPrefsPerAccountAndKeepDevicePrefsShared() throws {
        let defaults = try #require(UserDefaults(suiteName: "profile-settings-\(UUID().uuidString)"))
        // Pre-existing legacy unscoped preferences before multi-profile existed.
        defaults.set("abyss", forKey: "appearance.theme")
        defaults.set(SubtitleStyle.boxed.rawValue, forKey: "subtitles.style")
        defaults.set(false, forKey: "playback.matchContent")

        let settings = AppSettings(defaults: defaults)
        // First account inherits legacy preferences seamlessly.
        settings.attach(account: "srv:kristian")
        #expect(settings.themeId == "abyss")
        #expect(settings.subtitleStyle == .boxed)
        #expect(settings.matchContent == false)

        settings.hiddenLibraries = ["lib-kids"]
        settings.customAccentIndex = 3
        settings.maxBitrate = 20_000_000

        // Second account starts clean — no bleed from Kristian, but shares device hardware prefs.
        settings.attach(account: "srv:pat")
        #expect(settings.themeId == AppSettings.defaultTheme)
        #expect(settings.subtitleStyle == .classic)
        #expect(settings.hiddenLibraries.isEmpty)
        #expect(settings.customAccentIndex == nil)
        #expect(settings.matchContent == false)
        #expect(settings.maxBitrate == 20_000_000)

        // Pat customizes her own profile.
        settings.themeId = "ember"
        settings.subtitleStyle = .yellow
        settings.hiddenLibraries = ["lib-anime"]
        settings.customAccentIndex = 5

        // Switching back to Kristian restores Kristian's profile intact.
        settings.attach(account: "srv:kristian")
        #expect(settings.themeId == "abyss")
        #expect(settings.subtitleStyle == .boxed)
        #expect(settings.hiddenLibraries == ["lib-kids"])
        #expect(settings.customAccentIndex == 3)

        // And switching back to Pat restores Pat's profile intact.
        settings.attach(account: "srv:pat")
        #expect(settings.themeId == "ember")
        #expect(settings.subtitleStyle == .yellow)
        #expect(settings.hiddenLibraries == ["lib-anime"])
        #expect(settings.customAccentIndex == 5)
    }

    @Test func settingsSyncScopesCloudKeysPerAccountWithOneTimeLegacyClaim() throws {
        let defaults = try #require(UserDefaults(suiteName: "profile-sync-\(UUID().uuidString)"))
        let store = SettingsSyncTests.FakeStore()
        store.values = ["appearance.theme": "midnight", "subtitles.style": SubtitleStyle.outline.rawValue]

        let sync = SettingsSync(defaults: defaults, store: store, accountId: "srv:kristian")
        let settings = AppSettings(defaults: defaults)
        settings.attach(account: "srv:kristian")
        settings.sync = sync
        sync.pull()
        settings.reloadSynced()

        #expect(settings.themeId == "midnight")
        #expect(settings.subtitleStyle == .outline)
        #expect(store.values["srv:kristian.appearance.theme"] as? String == "midnight")

        // Second account on the same Apple ID does NOT inherit legacy Kristian cloud settings.
        settings.attach(account: "srv:pat")
        sync.attach(account: "srv:pat")
        sync.pull()
        settings.reloadSynced()
        #expect(settings.themeId == AppSettings.defaultTheme)

        settings.themeId = "paper"
        #expect(store.values["srv:pat.appearance.theme"] as? String == "paper")
        #expect(store.values["srv:kristian.appearance.theme"] as? String == "midnight")
    }

    @Test func libraryUsageAndTrackMemoryAreIsolatedPerAccount() throws {
        let defaults = try #require(UserDefaults(suiteName: "profile-history-\(UUID().uuidString)"))
        let usage = LibraryUsage(defaults: defaults)
        let tracks = TrackMemory(defaults: defaults)

        usage.attach(account: "srv:kristian")
        usage.record("movies", weight: 5)
        tracks.attach(account: "srv:kristian")
        tracks.update(show: "show-1") { $0.audioLanguage = "jpn" }

        usage.attach(account: "srv:pat")
        #expect(usage.scores.isEmpty)
        usage.record("books", weight: 9)
        tracks.attach(account: "srv:pat")
        #expect(tracks.preference(forShow: "show-1") == nil)
        tracks.update(show: "show-1") { $0.audioLanguage = "eng" }

        usage.attach(account: "srv:kristian")
        #expect(usage.scores["movies"] == 5)
        #expect(usage.scores["books"] == nil)
        tracks.attach(account: "srv:kristian")
        #expect(tracks.preference(forShow: "show-1")?.audioLanguage == "jpn")
    }

    @Test func contentCacheScopesDiskAndMemoryPerAccount() async {
        let cache = ContentCache(name: "profile-cache-\(UUID().uuidString)")
        await cache.setScope("srv:kristian")
        await cache.store(["Kristian Film"], for: "home")
        #expect(await cache.value([String].self, for: "home") == ["Kristian Film"])

        await cache.setScope("srv:pat")
        #expect(await cache.value([String].self, for: "home") == nil)
        await cache.store(["Pat Film"], for: "home")

        await cache.setScope("srv:kristian")
        #expect(await cache.value([String].self, for: "home") == ["Kristian Film"])

        await cache.setScope("srv:pat")
        #expect(await cache.value([String].self, for: "home") == ["Pat Film"])
    }

    @Test func sharedServerKeychainSharesServerURLsWithoutSharingCredentials() throws {
        let shared = Keychain.inMemory()
        let kristianDefaults = try #require(UserDefaults(suiteName: "tv-kristian-\(UUID().uuidString)"))
        let patDefaults = try #require(UserDefaults(suiteName: "tv-pat-\(UUID().uuidString)"))

        let kristianStore = AccountStore(defaults: kristianDefaults, keychain: .inMemory(), sharedServers: shared)
        let server = ServerRecord(id: "srv-1", name: "Home Jellyfin", url: URL(string: "https://media.example.com")!, version: "10.11.0")
        let result = AuthenticationResult(
            user: UserDto(id: "u-kristian", name: "Kristian"),
            accessToken: "secret-kristian-token",
            serverId: "srv-1"
        )
        kristianStore.signIn(server: server, result: result)

        // Pat's separate Apple TV persona sees the configured server, but zero accounts or tokens.
        let patStore = AccountStore(defaults: patDefaults, keychain: .inMemory(), sharedServers: shared)
        #expect(patStore.servers.map(\.id) == ["srv-1"])
        #expect(patStore.accounts.isEmpty)
        #expect(patStore.activeAccountId == nil)
        #expect(patStore.restoreActiveSession() == nil)
    }
}

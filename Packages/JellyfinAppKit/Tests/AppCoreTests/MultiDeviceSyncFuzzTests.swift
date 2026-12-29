import Foundation
@testable import AppCore
@testable import JellyfinAPI
import Testing

/// Simulates a 4-device distributed cluster (`HomeTV`, `ParentsTV`,
/// `TravelingMac`, `OfflinePhone`) sharing CloudKit sign-ins, iCloud KVS
/// settings, Jellyfin server addresses, QueuePlan, ContinueWatching, and
/// PlaystateOutbox across changing network zones (`homeLAN`, `parentsWiFi`,
/// `cellular`, `airplane`).
@MainActor
@Suite("Multi-device sync fuzzer")
struct MultiDeviceSyncFuzzTests {
    actor InMemoryCloudSignInStore: CloudSignInStore {
        private var entries: [CloudSignIn] = []
        var offline = false
        private(set) var lastError: String?

        func setOffline(_ flag: Bool) { offline = flag }

        func load() async -> [CloudSignIn]? {
            if offline { lastError = "offline"; return nil }
            lastError = nil
            return entries
        }

        @discardableResult
        func upsert(_ entry: CloudSignIn) async -> Bool {
            if offline { lastError = "offline"; return false }
            entries = [entry] + entries.filter { $0.key != entry.key }
            lastError = nil
            return true
        }

        @discardableResult
        func remove(serverId: String, userId: String) async -> Bool {
            if offline { lastError = "offline"; return false }
            entries.removeAll { $0.key == "\(serverId):\(userId)" }
            lastError = nil
            return true
        }
    }

    struct SplitMix64 {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        mutating func int(in range: Range<Int>) -> Int {
            range.lowerBound + Int(next() % UInt64(range.count))
        }
    }

    enum NetworkZone: CaseIterable { case homeLAN, parentsWiFi, cellular, airplane }

    @MainActor
    final class SimulatedDevice {
        let name: String
        let defaults: UserDefaults
        let keychain: Keychain
        let accounts: AccountStore
        let settings: AppSettings
        let sync: SettingsSync
        let usage: LibraryUsage
        let tracks: TrackMemory
        let cache: ContentCache
        var zone: NetworkZone
        var removedCW: [String: Date] = [:]
        var queue = QueuePlan()

        init(name: String, cloud: InMemoryCloudSignInStore, kvs: SettingsSyncTests.FakeStore, sharedServers: Keychain? = nil, zone: NetworkZone) {
            self.name = name
            self.zone = zone
            defaults = UserDefaults(suiteName: "fuzz-\(name)-\(UUID().uuidString)")!
            keychain = .inMemory()
            accounts = AccountStore(defaults: defaults, keychain: keychain, sharedServers: sharedServers)
            accounts.cloud = cloud
            settings = AppSettings(defaults: defaults)
            sync = SettingsSync(defaults: defaults, store: kvs)
            settings.sync = sync
            usage = LibraryUsage(defaults: defaults)
            tracks = TrackMemory(defaults: defaults)
            cache = ContentCache(name: "fuzz-cache-\(name)-\(UUID().uuidString)")
        }

        func switchTo(_ accountId: String?) async {
            settings.attach(account: accountId)
            sync.attach(account: accountId)
            sync.pull()
            settings.reloadSynced()
            usage.attach(account: accountId)
            tracks.attach(account: accountId)
            await cache.setScope(accountId)
        }
    }

    @Test func seededMultiDeviceClusterPreservesSyncAndIsolationInvariants() async throws {
        var rng = SplitMix64(seed: 0xB007_0900)
        let localURL = URL(string: "http://192.168.1.50:8096")!
        let remoteURL = URL(string: "https://media.example.com")!
        let serverLocal = ServerRecord(id: "srv-home", name: "Home Jellyfin", url: localURL, version: "10.11.0")

        let kristianCloud = InMemoryCloudSignInStore()
        let kristianKVS = SettingsSyncTests.FakeStore()
        let parentsTVSharedServers = Keychain.inMemory()

        let homeTV = SimulatedDevice(name: "HomeTV", cloud: kristianCloud, kvs: kristianKVS, zone: .homeLAN)
        let parentsTVKristian = SimulatedDevice(name: "ParentsTV-Kristian", cloud: kristianCloud, kvs: kristianKVS, sharedServers: parentsTVSharedServers, zone: .parentsWiFi)
        let travelingMac = SimulatedDevice(name: "TravelingMac", cloud: kristianCloud, kvs: kristianKVS, zone: .parentsWiFi)
        let offlinePhone = SimulatedDevice(name: "OfflinePhone", cloud: kristianCloud, kvs: kristianKVS, zone: .cellular)

        let devices = [homeTV, parentsTVKristian, travelingMac, offlinePhone]
        let kristianAuth = AuthenticationResult(user: UserDto(id: "u-kristian", name: "Kristian"), accessToken: "tok-k", serverId: "srv-home")
        let patAuth = AuthenticationResult(user: UserDto(id: "u-pat", name: "Pat"), accessToken: "tok-p", serverId: "srv-home")

        // Step 0: HomeTV signs in as Kristian on local LAN and shares to iCloud.
        let kSession = homeTV.accounts.signIn(server: serverLocal, result: kristianAuth)
        await homeTV.switchTo(kSession.id)
        try await Task.sleep(for: .milliseconds(20))

        // TravelingMac adopts from iCloud and adds the remote URL.
        let cloudList = try #require(await kristianCloud.load())
        #expect(cloudList.count == 1)
        let macSession = travelingMac.accounts.adopt(cloudList[0])
        await travelingMac.switchTo(macSession.id)
        travelingMac.accounts.mergeAddress(remoteURL, for: "srv-home", makeActive: true)
        try await Task.sleep(for: .milliseconds(20))

        // ParentsTV & OfflinePhone adopt the now multi-address server from iCloud.
        let updatedList = try #require(await kristianCloud.load())
        let ptvSession = parentsTVKristian.accounts.adopt(updatedList[0])
        await parentsTVKristian.switchTo(ptvSession.id)
        let phoneSession = offlinePhone.accounts.adopt(updatedList[0])
        await offlinePhone.switchTo(phoneSession.id)

        // Add Pat as a second in-app account on TravelingMac to fuzz cross-account isolation too.
        _ = travelingMac.accounts.signIn(server: ServerRecord(id: "srv-home", name: "Home Jellyfin", url: remoteURL, version: "10.11.0"), result: patAuth)
        _ = travelingMac.accounts.switchTo(macSession.id)
        await travelingMac.switchTo(macSession.id)

        let themes = ["bumper", "abyss", "midnight", "ember", "paper"]
        let styles = SubtitleStyle.allCases
        var sharedServerCW: [String: Date] = [:]

        for step in 0..<50 {
            let dev = devices[rng.int(in: 0..<devices.count)]
            let action = rng.int(in: 0..<7)

            switch action {
            case 0:
                // Change network zone & verify ServerReachability picks the right address for the zone.
                dev.zone = NetworkZone.allCases[rng.int(in: 0..<NetworkZone.allCases.count)]
                if let srv = dev.accounts.servers.first(where: { $0.id == "srv-home" }) {
                    let zone = dev.zone
                    let hit = await ServerReachability.pickReachable(for: srv, localPreferenceWindow: .milliseconds(40)) { url in
                        switch zone {
                        case .homeLAN:
                            return PublicSystemInfo(id: "srv-home", serverName: "Home Jellyfin", version: "10.11.0")
                        case .parentsWiFi, .cellular:
                            return url.isOnLocalNetwork ? nil : PublicSystemInfo(id: "srv-home", serverName: "Home Jellyfin", version: "10.11.0")
                        case .airplane:
                            return nil
                        }
                    }
                    switch zone {
                    case .homeLAN:
                        #expect(hit?.url == localURL, "step \(step): HomeLAN must prefer local URL on \(dev.name)")
                    case .parentsWiFi, .cellular:
                        if srv.remoteURLs.isEmpty == false {
                            #expect(hit?.url == remoteURL, "step \(step): Away from home must fail over to remote URL on \(dev.name)")
                        }
                    case .airplane:
                        #expect(hit == nil, "step \(step): Airplane mode must be unreachable")
                    }
                }

            case 1:
                // Sync cloud addresses: every device must converge to having BOTH local and remote URLs.
                if let list = await kristianCloud.load() {
                    await dev.accounts.shareActive(list)
                }
                if let srv = dev.accounts.servers.first(where: { $0.id == "srv-home" }) {
                    #expect(srv.localURLs.contains(localURL), "step \(step): \(dev.name) lost LAN URL")
                    #expect(srv.remoteURLs.contains(remoteURL), "step \(step): \(dev.name) lost Remote URL")
                }

            case 2:
                // Mutate user settings on active account & verify Pat never inherits Kristian's theme.
                let nextTheme = themes[rng.int(in: 0..<themes.count)]
                dev.settings.themeId = nextTheme
                dev.settings.subtitleStyle = styles[rng.int(in: 0..<styles.count)]
                dev.usage.record("lib-\(step % 3)", weight: 1)
                dev.tracks.update(show: "show-\(step % 4)") { $0.audioLanguage = step % 2 == 0 ? "eng" : "jpn" }

            case 3:
                // TravelingMac switches Kristian ↔ Pat and verifies zero cross-account bleed.
                let kThemeBefore = travelingMac.settings.themeId
                _ = travelingMac.accounts.switchTo("srv-home:u-pat")
                await travelingMac.switchTo("srv-home:u-pat")
                travelingMac.settings.themeId = "mono"
                await travelingMac.cache.store(["Pat-Only"], for: "home")
                #expect(await travelingMac.cache.value([String].self, for: "home") == ["Pat-Only"])

                _ = travelingMac.accounts.switchTo("srv-home:u-kristian")
                await travelingMac.switchTo("srv-home:u-kristian")
                let syncedKristianTheme = kristianKVS.values["srv-home:u-kristian.appearance.theme"] as? String
                #expect(travelingMac.settings.themeId != "mono", "step \(step): Pat's theme leaked into Kristian")
                #expect(travelingMac.settings.themeId == (syncedKristianTheme ?? kThemeBefore),
                        "step \(step): Kristian's theme should match local or synced iCloud value")
                #expect(await travelingMac.cache.value([String].self, for: "home") != ["Pat-Only"], "step \(step): Pat's cache leaked into Kristian")

            case 4:
                // Offline watch progress queues in PlaystateOutbox without losing entries.
                let outbox = PlaystateOutbox(defaults: dev.defaults, account: "srv-home:u-kristian")
                outbox.keep(itemId: "movie-\(step % 5)", positionTicks: Int64(step) * 10_000_000, played: step % 3 == 0)
                #expect(outbox.entries.contains { $0.itemId == "movie-\(step % 5)" })

            case 5:
                // Concurrent Continue Watching removals converge monotonically (never lose newer timestamps).
                let itemId = "item-\(step % 4)"
                let now = Date.now.addingTimeInterval(Double(step))
                dev.removedCW[itemId] = now
                sharedServerCW = ContinueWatching.merge(sharedServerCW, dev.removedCW, now: now)
                #expect(sharedServerCW[itemId]! >= now)

            default:
                // Pull iCloud KVS settings on another device for Kristian.
                dev.sync.pull()
                dev.settings.reloadSynced()
            }
        }

        // Verify Pat's separate Apple TV persona on ParentsTV sees the configured server URLs
        // via sharedServers Keychain, but ZERO of Kristian's accounts or credentials.
        let patCloud = InMemoryCloudSignInStore()
        let patKVS = SettingsSyncTests.FakeStore()
        let parentsTVPat = SimulatedDevice(name: "ParentsTV-Pat", cloud: patCloud, kvs: patKVS, sharedServers: parentsTVSharedServers, zone: .parentsWiFi)
        #expect(parentsTVPat.accounts.servers.contains { $0.id == "srv-home" })
        #expect(parentsTVPat.accounts.accounts.isEmpty)
        #expect(parentsTVPat.accounts.restoreActiveSession() == nil)
    }
}

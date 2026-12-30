import Foundation
@testable import AppCore
@testable import JellyfinAPI
import Testing

@Suite("Server addresses & reachability")
struct ServerReachabilityTests {
    @MainActor
    @Test func serverRecordNormalizesAndMergesLocalAndRemoteAddresses() throws {
        #expect(ServerRecord.normalizeAddress("192.168.1.50")?.absoluteString == "http://192.168.1.50:8096")
        #expect(ServerRecord.normalizeAddress("jellyfin.example.com")?.absoluteString == "https://jellyfin.example.com")
        #expect(ServerRecord.normalizeAddress("https://jellyfin.example.com/")?.absoluteString == "https://jellyfin.example.com")
        #expect(ServerRecord.normalizeAddress("home.local")?.absoluteString == "http://home.local:8096")

        // Legacy JSON without alternateURLs decodes cleanly.
        let legacyJSON = #"{"id":"srv-1","name":"Home","url":"http://192.168.1.50:8096/","version":"10.11.0"}"#
        let decoded = try JSONDecoder().decode(ServerRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.url.absoluteString == "http://192.168.1.50:8096")
        #expect(decoded.alternateURLs.isEmpty)

        // Upserting the same server via remote URL preserves the local URL as an alternate.
        let defaults = try #require(UserDefaults(suiteName: "server-merge-\(UUID().uuidString)"))
        let store = AccountStore(defaults: defaults, keychain: .inMemory())
        store.upsert(server: decoded)
        store.upsert(server: ServerRecord(id: "srv-1", name: "Home", url: URL(string: "https://jellyfin.example.com")!, version: "10.11.0"))
        let saved = try #require(store.servers.first)
        #expect(saved.url.absoluteString == "https://jellyfin.example.com")
        #expect(saved.alternateURLs.map(\.absoluteString) == ["http://192.168.1.50:8096"])
        #expect(saved.localURLs.count == 1 && saved.remoteURLs.count == 1)
    }

    @Test func prefersLocalWhenBothRespondWithinWindow() async {
        let local = URL(string: "http://192.168.1.50:8096")!
        let remote = URL(string: "https://jellyfin.example.com")!
        let server = ServerRecord(id: "srv-1", name: "Home", url: remote, version: "10.11.0", alternateURLs: [local])

        let winner = await ServerReachability.pickReachable(for: server, localPreferenceWindow: .milliseconds(300)) { url in
            if url == local { try? await Task.sleep(for: .milliseconds(40)) }
            return PublicSystemInfo(id: "srv-1", serverName: "Home", version: "10.11.0")
        }
        #expect(winner?.url == local)
    }

    @Test func failsOverImmediatelyToRemoteWhenLocalFailsFast() async {
        let local = URL(string: "http://192.168.1.50:8096")!
        let remote = URL(string: "https://jellyfin.example.com")!
        let server = ServerRecord(id: "srv-1", name: "Home", url: local, version: "10.11.0", alternateURLs: [remote])

        let start = ContinuousClock.now
        let winner = await ServerReachability.pickReachable(for: server, localPreferenceWindow: .seconds(5)) { url in
            if url == local { return nil }
            return PublicSystemInfo(id: "srv-1", serverName: "Home", version: "10.11.0")
        }
        #expect(winner?.url == remote)
        #expect(start.duration(to: .now) < .seconds(1), "must not wait out localPreferenceWindow when local fails fast")
    }

    @Test func failsOverToRemoteWhenLocalHangsPastWindow() async {
        let local = URL(string: "http://192.168.1.50:8096")!
        let remote = URL(string: "https://jellyfin.example.com")!
        let server = ServerRecord(id: "srv-1", name: "Home", url: local, version: "10.11.0", alternateURLs: [remote])

        let winner = await ServerReachability.pickReachable(for: server, localPreferenceWindow: .milliseconds(120)) { url in
            if url == local {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            return PublicSystemInfo(id: "srv-1", serverName: "Home", version: "10.11.0")
        }
        #expect(winner?.url == remote)
    }

    @Test func rejectsDifferentServerOnSameLocalIPAndPicksMatchingRemote() async {
        let local = URL(string: "http://192.168.1.50:8096")!
        let remote = URL(string: "https://jellyfin.example.com")!
        let server = ServerRecord(id: "srv-mine", name: "Home", url: local, version: "10.11.0", alternateURLs: [remote])

        let winner = await ServerReachability.pickReachable(for: server, localPreferenceWindow: .milliseconds(200)) { url in
            if url == local {
                return PublicSystemInfo(id: "srv-stranger", serverName: "Someone Else", version: "10.11.0")
            }
            return PublicSystemInfo(id: "srv-mine", serverName: "Home", version: "10.11.0")
        }
        #expect(winner?.url == remote)
    }

    @Test func extractsLocalAddressFromPublicSystemInfo() {
        var info = PublicSystemInfo(id: "srv-1", serverName: "Home", version: "10.11.0")
        info.localAddress = "http://192.168.1.50:8096/"
        #expect(ServerReachability.reportedLocalURL(from: info)?.absoluteString == "http://192.168.1.50:8096")

        info.localAddress = "https://public.example.com"
        #expect(ServerReachability.reportedLocalURL(from: info) == nil)

        // Reverse proxies / Cloudflare Tunnel emit loopback `LocalAddress` — must never be saved.
        info.localAddress = "http://127.0.0.1:8096"
        #expect(ServerReachability.reportedLocalURL(from: info) == nil)
        info.localAddress = "http://localhost:8096"
        #expect(ServerReachability.reportedLocalURL(from: info) == nil)

        // Public IPv6 literals are not local network addresses.
        #expect(URL(string: "https://[2606:4700::1]:8096")!.isOnLocalNetwork == false)
        #expect(URL(string: "http://[fe80::1]:8096")!.isOnLocalNetwork == true)
        #expect(URL(string: "http://127.0.0.1:8096")!.isLoopback == true)
        #expect(URL(string: "http://localhost:8096")!.isLoopback == true)
    }
}

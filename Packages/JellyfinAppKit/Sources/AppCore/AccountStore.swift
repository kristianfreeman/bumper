public import Foundation
#if os(iOS)
import UIKit
#endif
public import JellyfinAPI
public import Observation

public struct ServerRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: URL
    public var version: String?
    /// Additional known addresses for this server (e.g. a remote HTTPS URL
    /// alongside a home LAN address) used for automatic LAN-first failover.
    public var alternateURLs: [URL]

    public init(id: String, name: String, url: URL, version: String?, alternateURLs: [URL] = []) {
        self.id = id
        self.name = name
        self.url = Self.canonical(url)
        self.version = version
        self.alternateURLs = Self.deduplicate(alternateURLs, excluding: self.url)
    }

    private enum CodingKeys: String, CodingKey { case id, name, url, version, alternateURLs }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let rawURL = try c.decode(URL.self, forKey: .url)
        url = Self.canonical(rawURL)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        let alts = try c.decodeIfPresent([URL].self, forKey: .alternateURLs) ?? []
        alternateURLs = Self.deduplicate(alts, excluding: url)
    }

    /// All known addresses, active URL first, deduplicated.
    public var allURLs: [URL] { [url] + alternateURLs }
    public var localURLs: [URL] { allURLs.filter(\.isOnLocalNetwork) }
    public var remoteURLs: [URL] { allURLs.filter { !$0.isOnLocalNetwork } }

    /// Returns a copy with `candidates` merged into `alternateURLs` without
    /// discarding any existing address.
    public func merging(addresses candidates: [URL], active: URL? = nil) -> ServerRecord {
        let nextActive = active.map(Self.canonical) ?? url
        let pool = ([url] + alternateURLs + candidates).map(Self.canonical)
        return ServerRecord(id: id, name: name, url: nextActive, version: version, alternateURLs: pool)
    }

    /// Parses user input ("192.168.1.10", "jellyfin.example.com", "https://...")
    /// into a canonical server URL.
    public static func normalizeAddress(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let isIPOrLocal = text.hasPrefix("10.") || text.hasPrefix("192.168.") || text.hasPrefix("172.")
                || text.hasPrefix("127.") || text.contains(".local") || !text.contains(".")
                || text.contains(":")
            text = (isIPOrLocal ? "http://" : "https://") + text
        }
        if URLComponents(string: text)?.port == nil, text.hasPrefix("http://"), text.filter({ $0 == ":" }).count == 1 {
            text += ":8096"
        }
        guard let parsed = URL(string: text), let host = parsed.host(), !host.isEmpty else { return nil }
        return canonical(parsed)
    }

    /// Strips a trailing slash on bare root URLs so `https://host/` and
    /// `https://host` deduplicate cleanly.
    public static func canonical(_ url: URL) -> URL {
        var s = url.absoluteString
        while s.hasSuffix("/") && s.count > (url.scheme?.count ?? 0) + 3 { s.removeLast() }
        return URL(string: s) ?? url
    }

    private static func deduplicate(_ urls: [URL], excluding active: URL) -> [URL] {
        var seen: Set<String> = [canonical(active).absoluteString.lowercased()]
        var out: [URL] = []
        for raw in urls {
            let clean = canonical(raw)
            if seen.insert(clean.absoluteString.lowercased()).inserted { out.append(clean) }
        }
        return out
    }
}

public struct AccountRecord: Codable, Identifiable, Hashable, Sendable {
    public var serverId: String
    public var userId: String
    public var userName: String
    public var imageTag: String?
    public var lastUsed: Date

    public var id: String { "\(serverId):\(userId)" }

    public init(serverId: String, userId: String, userName: String, imageTag: String?, lastUsed: Date = .now) {
        self.serverId = serverId
        self.userId = userId
        self.userName = userName
        self.imageTag = imageTag
        self.lastUsed = lastUsed
    }
}

/// A signed-in user on a server, with a ready-to-use API client.
public struct UserSession: Sendable, Identifiable {
    public let server: ServerRecord
    public let account: AccountRecord
    public let client: JellyfinClient

    public var id: String { account.id }

    public init(server: ServerRecord, account: AccountRecord, client: JellyfinClient) {
        self.server = server
        self.account = account
        self.client = client
    }
}

/// Persists known servers and signed-in accounts. Metadata goes to
/// UserDefaults (small, persistent on tvOS); tokens go to the Keychain.
@MainActor
@Observable
public final class AccountStore {
    public private(set) var servers: [ServerRecord] = []
    public private(set) var accounts: [AccountRecord] = []
    public private(set) var activeAccountId: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain: Keychain
    /// Optional user-independent Keychain on tvOS: remembers known Jellyfin
    /// server URLs (no credentials) across Apple TV profiles on the same TV so
    /// switching to another family member's profile skips typing the URL again.
    @ObservationIgnored private let sharedServers: Keychain?
    @ObservationIgnored private let protocolClasses: [AnyClass]
    @ObservationIgnored private var sessions: [String: URLSession] = [:]
    /// Your sign-ins on your other devices (CloudKit); nil in tests.
    @ObservationIgnored public var cloud: (any CloudSignInStore)?

    private enum Keys {
        static let servers = "accounts.servers"
        static let accounts = "accounts.accounts"
        static let active = "accounts.active"
        static let deviceId = "device.id"
        static let sharedServers = "shared.servers"
    }

    /// - Parameter protocolClasses: injected URLProtocols (the mock server in UI tests).
    public init(defaults: UserDefaults = .standard, keychain: Keychain = Keychain(), sharedServers: Keychain? = nil, protocolClasses: [AnyClass] = []) {
        self.defaults = defaults
        self.keychain = keychain
        self.sharedServers = sharedServers
        self.protocolClasses = protocolClasses
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Keys.servers), let s = try? decoder.decode([ServerRecord].self, from: data) { servers = s }
        if let raw = sharedServers?.get(Keys.sharedServers),
           let shared = try? decoder.decode([ServerRecord].self, from: Data(raw.utf8)) {
            for s in shared {
                if let idx = servers.firstIndex(where: { $0.id == s.id }) {
                    // Merge any newly learned alternate URLs (e.g. remote URL added
                    // under another Apple TV profile) without overriding local active URL.
                    servers[idx] = servers[idx].merging(addresses: s.allURLs, active: servers[idx].url)
                } else {
                    servers.append(s)
                }
            }
        }
        if let data = defaults.data(forKey: Keys.accounts), let a = try? decoder.decode([AccountRecord].self, from: data) { accounts = a }
        activeAccountId = defaults.string(forKey: Keys.active)
    }

    // MARK: Device identity

    /// Stable per-install identifier. Jellyfin keys sessions by DeviceId, so
    /// each *user* gets a derived id (otherwise signing in a second user on the
    /// same TV kicks the first one's session).
    public var baseDeviceId: String {
        if let id = keychain.get(Keys.deviceId) { return id }
        let id = UUID().uuidString
        keychain.set(id, for: Keys.deviceId)
        return id
    }

    public func clientInfo(forUser userId: String?) -> ClientInfo {
        let base = baseDeviceId
        let deviceId = userId.map { "\(base)-\($0.prefix(8))" } ?? base
        return ClientInfo(client: Brand.displayName, device: deviceName, deviceId: deviceId, version: Brand.version)
    }

    private var deviceName: String {
        #if os(tvOS)
        "Apple TV"
        #elseif os(iOS)
        // The model ("iPhone", "iPad"): the user's own device name needs an entitlement.
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    private func urlSession(for serverId: String) -> URLSession {
        if let s = sessions[serverId] { return s }
        let s = JellyfinClient.makeSession(protocolClasses: protocolClasses)
        sessions[serverId] = s
        return s
    }

    // MARK: Clients

    /// Unauthenticated client for probing / signing in to a server.
    public func anonymousClient(for url: URL) -> JellyfinClient {
        JellyfinClient(baseURL: url, clientInfo: clientInfo(forUser: nil), session: JellyfinClient.makeSession(protocolClasses: protocolClasses))
    }

    /// Short-timeout ephemeral URLSession inheriting any injected test
    /// `protocolClasses` for fast LAN/remote reachability probes.
    public func makeProbeSession(timeout: TimeInterval = 3.0) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 1.5
        config.waitsForConnectivity = false
        config.protocolClasses = protocolClasses + (config.protocolClasses ?? [])
        return URLSession(configuration: config)
    }

    /// A client for signing in with Quick Connect / password, using the
    /// per-user device id once we know who the user is.
    public func client(for server: ServerRecord, userId: String? = nil) -> JellyfinClient {
        JellyfinClient(baseURL: server.url, clientInfo: clientInfo(forUser: userId), session: urlSession(for: server.id))
    }

    // MARK: Mutations

    public func upsert(server: ServerRecord) {
        let merged: ServerRecord
        if let existing = servers.first(where: { $0.id == server.id }) {
            merged = server.merging(addresses: existing.allURLs, active: server.url)
        } else {
            merged = server
        }
        servers.removeAll { $0.id == merged.id }
        servers.insert(merged, at: 0)
        persist()
    }

    /// Adds an alternate (or new active) address to an existing server without
    /// forgetting its previous address(es).
    @discardableResult
    public func mergeAddress(_ url: URL, for serverId: String, makeActive: Bool = false) -> ServerRecord? {
        guard let i = servers.firstIndex(where: { $0.id == serverId }) else { return nil }
        let updated = servers[i].merging(addresses: [url], active: makeActive ? url : servers[i].url)
        guard updated != servers[i] else { return updated }
        servers[i] = updated
        persist()
        syncServerToCloud(updated)
        return updated
    }

    /// Removes one saved address from a server (never removing the last one).
    @discardableResult
    public func removeAddress(_ url: URL, for serverId: String) -> ServerRecord? {
        guard let i = servers.firstIndex(where: { $0.id == serverId }) else { return nil }
        let target = ServerRecord.canonical(url).absoluteString.lowercased()
        let remaining = servers[i].allURLs.filter { ServerRecord.canonical($0).absoluteString.lowercased() != target }
        guard let nextActive = remaining.first else { return servers[i] }
        let updated = ServerRecord(id: servers[i].id, name: servers[i].name, url: nextActive, version: servers[i].version, alternateURLs: Array(remaining.dropFirst()))
        servers[i] = updated
        persist()
        syncServerToCloud(updated)
        return updated
    }

    /// Switches the active server URL (e.g. local ↔ remote failover) and
    /// returns the rebuilt active session when `serverId` is active.
    @discardableResult
    public func setActiveURL(_ url: URL, for serverId: String) -> UserSession? {
        guard mergeAddress(url, for: serverId, makeActive: true) != nil else { return nil }
        return restoreActiveSession()
    }

    private func syncServerToCloud(_ server: ServerRecord) {
        guard let cloud, let id = activeAccountId, let account = accounts.first(where: { $0.id == id }),
              account.serverId == server.id, let token = keychain.get(tokenKey(id)) else { return }
        let entry = CloudSignIn(server: server, account: account, token: token)
        Task { _ = await cloud.upsert(entry) }
    }

    /// Records a successful sign-in and makes it the active account.
    @discardableResult
    public func signIn(server: ServerRecord, result: AuthenticationResult) -> UserSession {
        upsert(server: server)
        let account = AccountRecord(serverId: server.id, userId: result.user.id, userName: result.user.name ?? "User", imageTag: result.user.primaryImageTag)
        accounts.removeAll { $0.id == account.id }
        accounts.insert(account, at: 0)
        keychain.set(result.accessToken, for: tokenKey(account.id))
        activeAccountId = account.id
        persist()
        if let cloud {
            let entry = CloudSignIn(server: server, account: account, token: result.accessToken)
            Task { if await cloud.upsert(entry) { self.markSeenInCloud(account.id) } }
        }
        return session(for: account, token: result.accessToken, server: server)
    }

    /// Signed in with another device's token (its server has Quick Connect
    /// off): the same sign-in, shared.
    @discardableResult
    public func adopt(_ entry: CloudSignIn) -> UserSession {
        upsert(server: entry.server)
        var account = entry.account
        account.lastUsed = .now
        accounts.removeAll { $0.id == account.id }
        accounts.insert(account, at: 0)
        keychain.set(entry.token, for: tokenKey(account.id))
        activeAccountId = account.id
        persist()
        markSeenInCloud(account.id)                                     // it came from iCloud
        return session(for: account, token: entry.token, server: entry.server)
    }

    /// Signed out on another device: the account was in iCloud (`list`, just
    /// read), and isn't now.
    public func signedOutElsewhere(_ list: [CloudSignIn]) -> Bool {
        guard cloud != nil, let id = activeAccountId, let account = accounts.first(where: { $0.id == id }),
              defaults.bool(forKey: "cloud.seen.v2.\(id)") else { return false }
        return !list.contains { $0.server.id == account.serverId && $0.account.userId == account.userId }
    }

    /// Signed in before iCloud sign-in existed: put it there for the others.
    /// Also merges any alternate addresses another device discovered for the
    /// same server (e.g. a remote HTTPS URL added on your Mac).
    /// Returns `true` when new addresses were merged into the local server record.
    @discardableResult
    public func shareActive(_ list: [CloudSignIn]) async -> Bool {
        guard let cloud, let id = activeAccountId, let account = accounts.first(where: { $0.id == id }),
              var server = servers.first(where: { $0.id == account.serverId }), let token = keychain.get(tokenKey(id)) else { return false }
        var learnedNewAddresses = false
        if let remote = list.first(where: { $0.server.id == server.id && $0.account.userId == account.userId }) {
            markSeenInCloud(id)
            let merged = server.merging(addresses: remote.server.allURLs, active: server.url)
            if merged != server {
                server = merged
                upsert(server: merged)
                learnedNewAddresses = true
            }
            let cloudMerged = remote.server.merging(addresses: server.allURLs, active: remote.server.url)
            if cloudMerged != remote.server {
                _ = await cloud.upsert(CloudSignIn(server: server, account: account, token: token))
            }
        } else if await cloud.upsert(CloudSignIn(server: server, account: account, token: token)) {
            markSeenInCloud(id)
        }
        return learnedNewAddresses
    }

    /// Only once it's really in iCloud: then its going means signed out elsewhere.
    private func markSeenInCloud(_ accountId: String) { defaults.set(true, forKey: "cloud.seen.v2.\(accountId)") }

    /// The server's current name and picture for an account (they change
    /// there: a new profile picture has a new tag). Returns whether it changed.
    @discardableResult
    public func updateProfile(_ accountId: String, name: String?, imageTag: String?) -> Bool {
        guard let i = accounts.firstIndex(where: { $0.id == accountId }) else { return false }
        let name = name ?? accounts[i].userName
        guard accounts[i].userName != name || accounts[i].imageTag != imageTag else { return false }
        accounts[i].userName = name
        accounts[i].imageTag = imageTag
        persist()
        return true
    }

    public func signOut(_ accountId: String) {
        if let account = accounts.first(where: { $0.id == accountId }) {
            if let cloud { Task { await cloud.remove(serverId: account.serverId, userId: account.userId) } }   // everywhere
        }
        defaults.removeObject(forKey: "cloud.seen.v2.\(accountId)")
        accounts.removeAll { $0.id == accountId }
        keychain.remove(tokenKey(accountId))
        #if os(tvOS)
        if sharedServers != nil, !keychain.isInMemory {
            let legacy = Keychain(service: keychain.service, synchronizable: keychain.synchronizable, userIndependent: true)
            legacy.remove(tokenKey(accountId))
        }
        #endif
        if activeAccountId == accountId { activeAccountId = nil }
        persist()
    }

    public func switchTo(_ accountId: String) -> UserSession? {
        guard var account = accounts.first(where: { $0.id == accountId }) else { return nil }
        account.lastUsed = .now
        accounts.removeAll { $0.id == accountId }
        accounts.insert(account, at: 0)
        activeAccountId = accountId
        persist()
        return restoreActiveSession()
    }

    /// Rebuilds the last session synchronously at launch: no network needed,
    /// so the home screen can render from cache immediately.
    public func restoreActiveSession() -> UserSession? {
        guard let id = activeAccountId,
              let account = accounts.first(where: { $0.id == id }),
              let server = servers.first(where: { $0.id == account.serverId }) else { return nil }
        #if os(tvOS)
        var token = keychain.get(tokenKey(id))
        // One-time upgrade migration from pre-0.8.0 tvOS builds where tokens
        // lived in the user-independent Keychain before multi-user isolation.
        if token == nil, sharedServers != nil, !keychain.isInMemory {
            let legacy = Keychain(service: keychain.service, synchronizable: keychain.synchronizable, userIndependent: true)
            if let migrated = legacy.get(tokenKey(id)) {
                keychain.set(migrated, for: tokenKey(id))
                legacy.remove(tokenKey(id))
                token = migrated
            }
        }
        #else
        let token = keychain.get(tokenKey(id))
        #endif
        guard let token else { return nil }
        return session(for: account, token: token, server: server)
    }

    private func session(for account: AccountRecord, token: String, server: ServerRecord) -> UserSession {
        let client = client(for: server, userId: account.userId).authenticated(token: token, userId: account.userId)
        return UserSession(server: server, account: account, client: client)
    }

    private func tokenKey(_ accountId: String) -> String { "token.\(accountId)" }

    private func persist() {
        let encoder = JSONEncoder()
        let encodedServers = try? encoder.encode(servers)
        defaults.set(encodedServers, forKey: Keys.servers)
        defaults.set(try? encoder.encode(accounts), forKey: Keys.accounts)
        defaults.set(activeAccountId, forKey: Keys.active)
        if let sharedServers, let encodedServers, let text = String(data: encodedServers, encoding: .utf8) {
            sharedServers.set(text, for: Keys.sharedServers)
        }
    }
}

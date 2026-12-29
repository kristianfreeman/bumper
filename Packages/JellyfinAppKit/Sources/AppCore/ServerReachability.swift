public import Foundation
public import JellyfinAPI

/// Picks the best reachable address for a server that has both local (LAN) and
/// remote (internet) URLs. Prefers local whenever it answers quickly so home
/// playback stays on direct LAN, and fails over seamlessly to remote when away
/// from home (or when local network access is unavailable).
public enum ServerReachability {
    public struct Result: Sendable, Equatable {
        public let url: URL
        public let info: PublicSystemInfo
    }

    /// Probes every candidate address in parallel. Returns a local address if
    /// one responds with matching server ID within `localPreferenceWindow`;
    /// otherwise returns the first responding remote address.
    public static func pickReachable(
        for server: ServerRecord,
        localPreferenceWindow: Duration = .milliseconds(1200),
        probe: @escaping @Sendable (URL) async -> PublicSystemInfo?
    ) async -> Result? {
        let candidates = server.allURLs
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 {
            guard let info = await probe(candidates[0]), matches(info, serverId: server.id) else { return nil }
            return Result(url: candidates[0], info: info)
        }

        let localCandidates = candidates.filter(\.isOnLocalNetwork)
        let remoteCandidates = candidates.filter { !$0.isOnLocalNetwork }

        enum ProbeOutcome: Sendable {
            case local(Result?)
            case remote(Result?)
            case localWindowExpired
        }

        // If we have both local and remote addresses, probe both concurrently:
        // give local a brief head start so we stay on fast LAN at home, but
        // fail over immediately if all local probes fail fast (e.g. away from
        // home / EHOSTUNREACH / Local Network permission off).
        return await withTaskGroup(of: ProbeOutcome.self) { group in
            for url in localCandidates {
                group.addTask {
                    guard let info = await probe(url), matches(info, serverId: server.id) else { return .local(nil) }
                    return .local(Result(url: url, info: info))
                }
            }
            for url in remoteCandidates {
                group.addTask {
                    guard let info = await probe(url), matches(info, serverId: server.id) else { return .remote(nil) }
                    return .remote(Result(url: url, info: info))
                }
            }

            var remainingLocal = localCandidates.count
            var firstRemote: Result?
            var timerScheduled = false

            while let next = await group.next() {
                switch next {
                case .local(let hit):
                    remainingLocal -= 1
                    if let hit {
                        group.cancelAll()
                        return hit
                    }
                    // Every local probe failed fast: if remote already answered, use it immediately.
                    if remainingLocal == 0, let remote = firstRemote {
                        group.cancelAll()
                        return remote
                    }
                case .remote(let hit):
                    guard let hit else { continue }
                    if remainingLocal == 0 {
                        group.cancelAll()
                        return hit
                    }
                    if firstRemote == nil {
                        firstRemote = hit
                        if !timerScheduled {
                            timerScheduled = true
                            let wait = localPreferenceWindow
                            group.addTask {
                                try? await Task.sleep(for: wait)
                                return .localWindowExpired
                            }
                        }
                    }
                case .localWindowExpired:
                    if let remote = firstRemote {
                        group.cancelAll()
                        return remote
                    }
                }
            }

            return firstRemote
        }
    }

    /// Extracts a valid local URL reported by Jellyfin's `/System/Info/Public`
    /// (`LocalAddress`), if present and on a local network.
    public static func reportedLocalURL(from info: PublicSystemInfo) -> URL? {
        guard let raw = info.localAddress, let url = ServerRecord.normalizeAddress(raw), url.isOnLocalNetwork else { return nil }
        return url
    }

    private static func matches(_ info: PublicSystemInfo, serverId: String) -> Bool {
        guard let reported = info.id, !reported.isEmpty else { return true }
        return reported == serverId
    }
}

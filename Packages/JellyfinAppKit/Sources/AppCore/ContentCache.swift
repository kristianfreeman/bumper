import Foundation
import Instrumentation
import Synchronization

/// Stale-while-revalidate store for API responses.
///
/// Launch paints the home screen from the last snapshot *immediately* (no
/// spinner), then refreshes from the server and swaps in the diff. Scope
/// switching (`setScopeSync` / `setScope`) is atomic and synchronous via
/// `Mutex`, while all disk I/O runs `@concurrent` outside the lock so
/// `@MainActor` callers never stall on file I/O or background catalog writes.
public final class ContentCache: Sendable {
    public static let shared = ContentCache()

    private struct State {
        let root: URL
        var directory: URL
        var scope: String?
        var memory: [String: Data] = [:]
    }

    private let state: Mutex<State>

    public init(name: String = "content") {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let base = caches.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        state = Mutex(State(root: base, directory: base, scope: nil, memory: [:]))
    }

    /// Synchronously partitions both in-memory and on-disk caches per account
    /// so immediate reads from `MainTabView` / `HomeView` on launch or account
    /// switch always see the right account's directory with zero race.
    public func setScopeSync(_ scope: String?) {
        let dirToCreate: URL? = state.withLock { s in
            guard s.scope != scope else { return nil }
            s.scope = scope
            s.memory.removeAll()
            if let scope, !scope.isEmpty {
                s.directory = s.root.appending(path: Self.safeName(scope), directoryHint: .isDirectory)
            } else {
                s.directory = s.root
            }
            return s.directory
        }
        if let dirToCreate {
            try? FileManager.default.createDirectory(at: dirToCreate, withIntermediateDirectories: true)
        }
    }

    /// Async wrapper preserved for existing callers and tests.
    public func setScope(_ scope: String?) async {
        setScopeSync(scope)
    }

    @concurrent
    public func value<T: Decodable & Sendable>(_ type: T.Type, for key: String) async -> T? {
        let (cached, url, capturedScope): (Data?, URL, String?) = state.withLock { s in
            (s.memory[key], s.directory.appending(path: Self.safeName(key) + ".json"), s.scope)
        }
        let data: Data?
        if let cached {
            data = cached
        } else if let loaded = try? Data(contentsOf: url) {
            state.withLock { s in
                if s.scope == capturedScope { s.memory[key] = loaded }
            }
            data = loaded
        } else {
            data = nil
        }
        guard let data else { return nil }
        return try? Perf.measureSync("cache.decode", .apiDecode) { try JSONDecoder().decode(T.self, from: data) }
    }

    @concurrent
    public func store<T: Encodable & Sendable>(_ value: T, for key: String) async {
        guard !Task.isCancelled, let data = try? JSONEncoder().encode(value) else { return }
        let (dir, url): (URL, URL) = state.withLock { s in
            guard !Task.isCancelled else { return (s.directory, s.directory) }
            s.memory[key] = data
            return (s.directory, s.directory.appending(path: Self.safeName(key) + ".json"))
        }
        guard !Task.isCancelled, dir != url else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    @concurrent
    public func removeAll() async {
        let dir: URL = state.withLock { s in
            s.memory.removeAll()
            return s.directory
        }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Clears only a specific account's cache directory (used on sign-out so
    /// signing out one account never wipes another account's scoped cache).
    @concurrent
    public func removeScope(_ scope: String) async {
        let (dir, isActive): (URL, Bool) = state.withLock { s in
            let target = s.root.appending(path: Self.safeName(scope), directoryHint: .isDirectory)
            let active = s.scope == scope
            if active { s.memory.removeAll() }
            return (target, active)
        }
        try? FileManager.default.removeItem(at: dir)
        if isActive {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private static func safeName(_ raw: String) -> String {
        String(raw.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }
}

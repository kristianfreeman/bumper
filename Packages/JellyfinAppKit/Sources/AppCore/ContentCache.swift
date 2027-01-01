import Foundation
import Instrumentation
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

/// Stale-while-revalidate store for API responses.
///
/// Launch paints the home screen from the last snapshot *immediately* (no
/// spinner), then refreshes from the server and swaps in the diff. Scope
/// switching (`setScopeSync` / `setScope`) is atomic and synchronous via
/// `Mutex`, while all disk I/O runs `@concurrent` outside the lock so
/// `@MainActor` callers never stall on file I/O or background catalog writes.
public final class ContentCache: Sendable {
    public static let shared = ContentCache()
    /// In-memory ceiling for cached JSON payloads (disk cache holds everything).
    public static let maxMemoryBytes = 16 * 1024 * 1024

    private struct Entry {
        var data: Data
        var tick: UInt64
    }

    private struct State {
        let root: URL
        var directory: URL
        var scope: String?
        var memory: [String: Entry] = [:]
        var memoryBytes = 0
        var tick: UInt64 = 0

        mutating func insertMemory(_ data: Data, for key: String, limit: Int) {
            // Never cache a single oversized payload in RAM if it alone exceeds the cap.
            guard data.count <= limit else {
                if let old = memory.removeValue(forKey: key) { memoryBytes -= old.data.count }
                return
            }
            tick &+= 1
            if let old = memory.updateValue(Entry(data: data, tick: tick), forKey: key) {
                memoryBytes -= old.data.count
            }
            memoryBytes += data.count
            guard memoryBytes > limit else { return }
            let target = limit * 3 / 4
            for (k, entry) in memory.sorted(by: { $0.value.tick < $1.value.tick }) where memoryBytes > target {
                memory.removeValue(forKey: k)
                memoryBytes -= entry.data.count
            }
        }

        mutating func clearMemory() {
            memory.removeAll()
            memoryBytes = 0
        }
    }

    private let state: Mutex<State>
    private let memoryLimitBytes: Int
    #if canImport(UIKit)
    nonisolated(unsafe) private var memoryWarningObserver: (any NSObjectProtocol)?
    #endif

    public init(name: String = "content", memoryLimitBytes: Int = ContentCache.maxMemoryBytes) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let base = caches.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.memoryLimitBytes = max(0, memoryLimitBytes)
        self.state = Mutex(State(root: base, directory: base, scope: nil))
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.purgeMemory()
        }
        #endif
    }

    deinit {
        #if canImport(UIKit)
        if let observer = unsafe memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    /// Drops only in-memory JSON blobs (disk cache stays intact).
    public func purgeMemory() {
        state.withLock { $0.clearMemory() }
    }

    /// Current in-memory byte count (tests).
    var currentMemoryBytes: Int {
        state.withLock { $0.memoryBytes }
    }

    /// Synchronously partitions both in-memory and on-disk caches per account
    /// so immediate reads from `MainTabView` / `HomeView` on launch or account
    /// switch always see the right account's directory with zero race.
    public func setScopeSync(_ scope: String?) {
        let dirToCreate: URL? = state.withLock { s in
            guard s.scope != scope else { return nil }
            s.scope = scope
            s.clearMemory()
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
            if var entry = s.memory[key] {
                s.tick &+= 1
                entry.tick = s.tick
                s.memory[key] = entry
                return (entry.data, s.directory.appending(path: Self.safeName(key) + ".json"), s.scope)
            }
            return (nil, s.directory.appending(path: Self.safeName(key) + ".json"), s.scope)
        }
        let data: Data?
        if let cached {
            data = cached
        } else if let loaded = try? Data(contentsOf: url) {
            state.withLock { s in
                if s.scope == capturedScope { s.insertMemory(loaded, for: key, limit: memoryLimitBytes) }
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
            s.insertMemory(data, for: key, limit: memoryLimitBytes)
            return (s.directory, s.directory.appending(path: Self.safeName(key) + ".json"))
        }
        guard !Task.isCancelled, dir != url else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    @concurrent
    public func removeAll() async {
        let dir: URL = state.withLock { s in
            s.clearMemory()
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
            if active { s.clearMemory() }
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

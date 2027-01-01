public import CoreGraphics
public import Foundation
import CryptoKit
import ImageIO
import JellyfinAPI
import Instrumentation
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

public struct ImageRequest: Hashable, Sendable {
    public let url: URL
    /// Longest edge in *pixels* we will display at. The decoded bitmap is never
    /// larger than this, so memory ≈ what's on screen.
    public let maxPixelSize: Int
    /// Cache key, computed once (cards look it up on every render; parsing the
    /// URL each time was measurable on A10X Apple TVs). Ignores auth params so
    /// a token refresh doesn't bust the cache.
    public let key: String

    public init(url: URL, maxPixelSize: Int) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        let s = url.absoluteString
        if s.contains("api_key") || s.contains("ApiKey"), var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = c.queryItems?.filter { $0.name != "api_key" && $0.name != "ApiKey" }
            key = (c.url?.absoluteString ?? s) + "#\(maxPixelSize)"
        } else {
            key = s + "#\(maxPixelSize)"
        }
    }

    public static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    public func hash(into h: inout Hasher) { h.combine(key) }
}

public enum ImagePriority: Sendable {
    case visible, prefetch

    var taskPriority: TaskPriority { self == .visible ? .userInitiated : .utility }
}

/// Fetch → disk cache → downsample/decode (off main) → memory cache.
///
/// Design goals, in order:
/// 1. A card that scrolls back into view shows its image *synchronously*
///    (`cachedImage`), never flashing a placeholder.
/// 2. Identical concurrent requests share one download + one decode.
/// 3. Decode never happens on the main thread, and is always downsampled.
public final class ImagePipeline: Sendable {
    public static let shared = ImagePipeline()

    private let memory: MemoryCache
    private let disk: DiskCache
    private struct Flight {
        let id: UInt64
        let task: Task<CGImage, any Error>
        /// Who's waiting for it; when the last stops (its card scrolled
        /// away), the fetch is dropped.
        var waiters: Int
    }
    private let inflight = Mutex<(next: UInt64, flights: [String: Flight])>((0, [:]))
    private let session = Mutex<URLSession>(ImagePipeline.makeSession(protocolClasses: []))
    #if canImport(UIKit)
    nonisolated(unsafe) private var memoryWarningObserver: (any NSObjectProtocol)?
    #endif

    #if os(macOS)
    public static let defaultMemoryLimitBytes = 192 * 1024 * 1024
    #else
    public static let defaultMemoryLimitBytes = 96 * 1024 * 1024
    #endif

    public init(memoryLimitBytes: Int = ImagePipeline.defaultMemoryLimitBytes, diskLimitBytes: Int = 768 * 1024 * 1024) {
        memory = MemoryCache(costLimit: memoryLimitBytes)
        disk = DiskCache(name: "images", limitBytes: diskLimitBytes)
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

    /// Mock-server injection for UI tests.
    public func configure(protocolClasses: [AnyClass]) {
        session.withLock { $0 = Self.makeSession(protocolClasses: protocolClasses) }
    }

    private static func makeSession(protocolClasses: [AnyClass]) -> URLSession {
        let config = URLSessionConfiguration.default
        config.urlCache = nil               // we run our own disk cache
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 20
        if !protocolClasses.isEmpty { config.protocolClasses = protocolClasses + (config.protocolClasses ?? []) }
        return URLSession(configuration: config)
    }

    // MARK: Public API

    /// Synchronous memory-cache lookup. Safe (and cheap) to call from `body`.
    public func cachedImage(for request: ImageRequest) -> CGImage? {
        let image = memory.get(request.key)
        if image != nil { Metrics.shared.record(.imageMemoryHit, value: 1) }
        return image
    }

    public func image(for request: ImageRequest, priority: ImagePriority = .visible) async throws -> CGImage {
        if let hit = memory.get(request.key) { return hit }
        let task = inflight.withLock { state -> Task<CGImage, any Error> in
            if var existing = state.flights[request.key] {
                existing.waiters += 1
                state.flights[request.key] = existing
                return existing.task
            }
            state.next &+= 1
            let id = state.next
            let task = Task(priority: priority.taskPriority) { [self] in
                defer { finish(request.key, id: id) }
                return try await load(request, urgent: priority != .prefetch)
            }
            state.flights[request.key] = Flight(id: id, task: task, waiters: 1)
            return task
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            stopWaiting(request.key)
        }
    }

    private func finish(_ key: String, id: UInt64) {
        inflight.withLock { state in
            if state.flights[key]?.id == id { state.flights.removeValue(forKey: key) }
        }
    }

    /// A card stopped waiting (it scrolled away): when nobody else is, the
    /// fetch is dropped — out of the queue, or cancelled mid-download.
    private func stopWaiting(_ key: String) {
        let orphan = inflight.withLock { state -> Task<CGImage, any Error>? in
            guard var flight = state.flights[key] else { return nil }
            flight.waiters -= 1
            guard flight.waiters <= 0 else { state.flights[key] = flight; return nil }
            state.flights.removeValue(forKey: key)
            return flight.task
        }
        orphan?.cancel()
    }

    /// Warms caches for items about to scroll into view.
    public func prefetch(_ requests: [ImageRequest]) {
        for request in requests where memory.get(request.key) == nil {
            Task(priority: .utility) { _ = try? await image(for: request, priority: .prefetch) }
        }
    }

    /// Drops only in-memory decoded bitmaps (leaving disk cache intact) under
    /// memory pressure or during full-screen playback.
    public func purgeMemory() {
        memory.removeAll()
    }

    public func removeAll() async {
        memory.removeAll()
        await disk.removeAll()
    }

    // MARK: Pipeline

    // MARK: Kept pictures

    /// Pictures that must outlast the cache (a downloaded album's cover): in
    /// Application Support, never evicted, used for that picture at any size.
    private static let keptFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "kept-images", directoryHint: .isDirectory)
    }()

    /// The same picture at any size: the path (item, type) and its tag.
    static func keptName(_ url: URL) -> String {
        let tag = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name.lowercased() == "tag" }?.value ?? ""
        let key = url.path + "|" + tag
        return key.utf8.reduce(into: UInt64(14695981039346656037)) { $0 = ($0 ^ UInt64($1)) &* 1099511628211 }.description
    }

    /// Keeps a picture on the device (fetching it now), for use with no
    /// connection. Does nothing when it's already kept.
    public func keep(_ request: ImageRequest) async {
        let file = Self.keptFolder.appending(path: Self.keptName(request.url))
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let urlSession = session.withLock { $0 }
        guard let (data, response) = try? await urlSession.data(from: request.url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
        try? FileManager.default.createDirectory(at: Self.keptFolder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private func kept(_ url: URL) -> Data? {
        try? Data(contentsOf: Self.keptFolder.appending(path: Self.keptName(url)))
    }

    private func load(_ request: ImageRequest, urgent: Bool) async throws -> CGImage {
        let data: Data
        if let cached = await disk.data(for: request.key) {
            data = cached
        } else if let kept = kept(request.url) {
            data = kept
        } else {
            // Fetches take turns too: what's on screen now first, never
            // all at once, and fewer while a page's metadata is on its way.
            try await FetchGate.shared.enter(urgent: urgent)
            defer { Task { await FetchGate.shared.leave() } }
            let urlSession = session.withLock { $0 }
            data = try await Perf.measure("image.fetch", .imageFetch) {
                let (data, response) = try await urlSession.data(from: request.url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                return data
            }
            await disk.store(data, for: request.key)
        }
        // Decodes take turns (visible images first): many at once crowded
        // the A10X's three cores and the page hitched while scrolling Home.
        await DecodeGate.shared.enter(urgent: urgent)
        defer { Task { await DecodeGate.shared.leave() } }
        let image = try Self.decode(data, maxPixelSize: request.maxPixelSize)
        memory.set(image, for: request.key)
        return image
    }

    /// ImageIO thumbnailing: decodes straight to the target size (never
    /// materialises the full-resolution bitmap) and forces the decode now, on
    /// this background thread, instead of lazily at first draw on main.
    static func decode(_ data: Data, maxPixelSize: Int) throws -> CGImage {
        try Perf.measureSync("image.decode", .imageDecode) {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { throw URLError(.cannotDecodeContentData) }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw URLError(.cannotDecodeContentData) }
            return image
        }
    }
}

// MARK: - Fetch gate

/// Picture downloads, in turn. Scrolling a long list (every artist) asked
/// for hundreds at once; the server resized them all in order, and the page
/// you then opened waited behind them. Now:
/// - a few at a time (fewer while metadata is on its way — `MetadataTraffic`);
/// - the newest first: what's on screen now, not what scrolled past;
/// - a card that scrolls away leaves the queue (its task is cancelled);
/// - prefetches only when nothing on screen is waiting and no metadata is.
actor FetchGate {
    static let shared: FetchGate = {
        let gate = FetchGate(limit: 6, busyLimit: 2, traffic: .shared)
        MetadataTraffic.shared.whenQuiet { Task { await gate.pump() } }
        return gate
    }()

    private let limit: Int
    private let busyLimit: Int
    private let traffic: MetadataTraffic
    private var running = 0
    private var next: UInt64 = 0
    private struct Waiter { let id: UInt64; let cont: CheckedContinuation<Void, any Error> }
    private var urgent: [Waiter] = []
    private var later: [Waiter] = []

    init(limit: Int, busyLimit: Int, traffic: MetadataTraffic) {
        self.limit = limit
        self.busyLimit = busyLimit
        self.traffic = traffic
    }

    private var room: Int { traffic.isBusy ? busyLimit : limit }

    var waiting: Int { urgent.count + later.count }

    func enter(urgent isUrgent: Bool) async throws {
        try Task.checkCancellation()
        if running < room, isUrgent || (urgent.isEmpty && !traffic.isBusy) { running += 1; return }
        next &+= 1
        let id = next
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                if isUrgent { urgent.append(Waiter(id: id, cont: cont)) } else { later.append(Waiter(id: id, cont: cont)) }
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    func leave() {
        running -= 1
        pump()
    }

    /// Lets waiting fetches go while there's room: the newest on-screen one
    /// first, prefetches only when there's nothing else and no metadata.
    func pump() {
        while running < room {
            if let w = urgent.popLast() {
                running += 1
                w.cont.resume()
            } else if !traffic.isBusy, !later.isEmpty {
                running += 1
                later.removeFirst().cont.resume()
            } else {
                return
            }
        }
    }

    private func drop(_ id: UInt64) {
        if let i = urgent.firstIndex(where: { $0.id == id }) {
            urgent.remove(at: i).cont.resume(throwing: CancellationError())
        } else if let i = later.firstIndex(where: { $0.id == id }) {
            later.remove(at: i).cont.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Decode gate

/// At most N decodes at a time (1 on a 3-core Apple TV 4K, 2 elsewhere),
/// visible images ahead of prefetches.
actor DecodeGate {
    static let shared = DecodeGate(limit: ProcessInfo.processInfo.activeProcessorCount <= 3 ? 1 : 2)

    private let limit: Int
    private var running = 0
    private var urgent: [CheckedContinuation<Void, Never>] = []
    private var later: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func enter(urgent isUrgent: Bool) async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { cont in
            if isUrgent { urgent.append(cont) } else { later.append(cont) }
        }
    }

    func leave() {
        if !urgent.isEmpty { urgent.removeFirst().resume() }
        else if !later.isEmpty { later.removeFirst().resume() }
        else { running -= 1 }
    }
}

// MARK: - Memory cache

/// Byte-cost-bounded LRU. Unlike NSCache it never evicts on a whim, so an
/// image that was on screen a moment ago is reliably still there.
final class MemoryCache: Sendable {
    private struct Entry { let image: CGImage; let cost: Int; var tick: UInt64 }
    private struct State { var entries: [String: Entry] = [:]; var cost = 0; var tick: UInt64 = 0 }

    private let state = Mutex(State())
    private let costLimit: Int

    init(costLimit: Int) { self.costLimit = costLimit }

    func get(_ key: String) -> CGImage? {
        state.withLock { s in
            guard var e = s.entries[key] else { return nil }
            s.tick &+= 1
            e.tick = s.tick
            s.entries[key] = e
            return e.image
        }
    }

    func set(_ image: CGImage, for key: String) {
        let cost = image.bytesPerRow * image.height
        state.withLock { s in
            s.tick &+= 1
            if let old = s.entries.updateValue(Entry(image: image, cost: cost, tick: s.tick), forKey: key) { s.cost -= old.cost }
            s.cost += cost
            guard s.cost > costLimit else { return }
            // Evict down to 80% in one pass so eviction cost is amortised.
            for (k, e) in s.entries.sorted(by: { $0.value.tick < $1.value.tick }) where s.cost > costLimit * 4 / 5 {
                s.entries.removeValue(forKey: k)
                s.cost -= e.cost
            }
        }
    }

    func removeAll() { state.withLock { $0 = State() } }
}

// MARK: - Disk cache

/// Content-addressed file cache in Caches/. tvOS may purge it at any time;
/// that's fine, it's only a cache.
actor DiskCache {
    private let directory: URL
    private let limitBytes: Int
    private var writesSinceTrim = 0

    init(name: String, limitBytes: Int) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appending(path: name, directoryHint: .isDirectory)
        self.limitBytes = limitBytes
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func path(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        return directory.appending(path: digest)
    }

    func data(for key: String) -> Data? {
        try? Data(contentsOf: path(for: key), options: .mappedIfSafe)
    }

    func store(_ data: Data, for key: String) {
        try? data.write(to: path(for: key), options: .atomic)
        writesSinceTrim += 1
        if writesSinceTrim > 500 {
            writesSinceTrim = 0
            trim()
        }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// LRU-ish: evict oldest-modified files until under the limit.
    private func trim() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var entries = files.compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.totalFileAllocatedSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > limitBytes else { return }
        entries.sort { $0.1 < $1.1 }
        for (url, _, size) in entries where total > limitBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}

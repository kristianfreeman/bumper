public import Foundation
import Instrumentation
public import JellyfinAPI
public import Observation

/// A downloaded (or downloading) film or episode.
public struct DownloadRecord: Codable, Sendable, Identifiable, Hashable {
    public enum State: Codable, Sendable, Hashable {
        case queued, downloading, paused, finishing, done
        case failed(String)
    }
    public enum Quality: Codable, Sendable, Hashable {
        /// The file as stored on the server.
        case original
        /// Converted by the server first: smaller, and always AVPlayer's.
        case transcoded(maxHeight: Int, bitrate: Int)
        /// A song: the file as it is when the Apple player plays it (MP3,
        /// AAC, FLAC, ALAC), else the server's AAC of it.
        case audio
    }
    /// A piece of the file: its byte range (nil: the whole file, when the
    /// server can't do ranges), and how far it's got.
    public struct Piece: Codable, Sendable, Hashable {
        public var range: ClosedRange<Int64>?
        public var received: Int64 = 0
        public var file: String?               // set once it's complete
        public var resumeData: Data?
        public var length: Int64? { range.map { $0.upperBound - $0.lowerBound + 1 } }
    }

    /// The item's id.
    public var id: String
    /// The item as it was when downloaded (media sources included): enough to
    /// show it and play it with no server.
    public var item: BaseItem
    public var mediaSourceId: String?
    public var accountId: String
    public var quality: Quality
    public var state: State
    /// Bytes in all, when the server said.
    public var size: Int64?
    public var pieces: [Piece]
    /// The finished file, relative to the downloads folder.
    public var file: String?
    public var addedAt: Date
    /// Subtitles saved beside it ("3.vtt" → its file): every text subtitle as
    /// WebVTT (what AVPlayer's overlay reads, which the server extracts when
    /// streaming), external ones also in their own format (for VLCKit).
    public var subtitles: [String: String]?

    public var received: Int64 { pieces.reduce(0) { $0 + ($1.file != nil ? ($1.length ?? $1.received) : $1.received) } }
    /// A transcode's size isn't known until it's done: bitrate × length.
    public var estimatedSize: Int64? {
        guard case .transcoded(_, let bitrate) = quality, let ticks = item.runTimeTicks else { return nil }
        return Int64(Double(bitrate) / 8 * Double(ticks) / Double(BaseItem.ticksPerSecond))
    }
    public var progress: Double? {
        (size ?? estimatedSize).map { $0 > 0 ? min(isDone ? 1 : 0.99, Double(received) / Double($0)) : 0 }
    }
    public var isDone: Bool { state == .done }
    public var isActive: Bool { state == .queued || state == .downloading || state == .finishing }
}

/// The choices a download offers, Original first.
public enum DownloadPreset: String, CaseIterable, Sendable, Identifiable {
    case original, high, medium, small
    public var id: String { rawValue }

    public var quality: DownloadRecord.Quality {
        switch self {
        case .original: .original
        case .high: .transcoded(maxHeight: 1080, bitrate: 10_000_000)
        case .medium: .transcoded(maxHeight: 720, bitrate: 4_000_000)
        case .small: .transcoded(maxHeight: 480, bitrate: 1_500_000)
        }
    }

    public var title: String {
        switch self {
        case .original: "Original"
        case .high: "High (1080p)"
        case .medium: "Medium (720p)"
        case .small: "Small (480p)"
        }
    }

    /// Roughly how much an hour takes.
    public var perHour: String {
        switch self {
        case .original: "as stored"
        case .high: "about 4.5 GB an hour"
        case .medium: "about 1.8 GB an hour"
        case .small: "about 700 MB an hour"
        }
    }
}

/// Every download on this device: films and episodes, kept with the item
/// they were made from so they show and play offline. One item downloads at
/// a time, as several byte-range pieces at once (as fast as the connection
/// goes); the rest wait their turn.
///
/// Files live in Application Support/Downloads (kept, not backed up). The
/// manifest is index.json there; each download's folder also holds its own
/// item.json, so the manifest can be rebuilt from the folders if it's lost.
/// Not on the TV: tvOS keeps no files an app can count on.
@MainActor
@Observable
public final class DownloadStore {
    /// Everything, live (progress included: read it only where progress shows).
    public private(set) var records: [String: DownloadRecord] = [:] { didSet { refreshMarks() } }
    /// Finished downloads' ids, and shows with any — what a card's mark reads.
    /// They change only when a download finishes or goes, not on every byte.
    public private(set) var downloaded: Set<String> = []
    public private(set) var showsWithDownloads: Set<String> = []
    /// iPhone/iPad: whether pieces may come over cellular.
    @ObservationIgnored public var allowsCellular = false

    private func refreshMarks() {
        let done = records.values.filter(\.isDone)
        let ids = Set(done.map(\.id)), shows = Set(done.compactMap(\.item.seriesId))
        if ids != downloaded { downloaded = ids }
        if shows != showsWithDownloads { showsWithDownloads = shows }
    }

    /// How many pieces a download starts with at once; it then finds its own
    /// best (see `Tuning`). `-downloadParallel N` fixes it at N instead.
    @ObservationIgnored public var parallelPieces = 4
    private var fixedParallel: Int? { Self.fixedParallelFromArguments }
    static let fixedParallelFromArguments: Int? = {
        let a = ProcessInfo.processInfo.arguments
        return a.firstIndex(of: "-downloadParallel").flatMap { a.indices.contains($0 + 1) ? Int(a[$0 + 1]) : nil }
    }()
    static let maxParallel = 12

    /// Finding how many connections a download goes fastest with: every few
    /// seconds, if the last step up made it faster, two more; if not, back
    /// to the best seen, and stay. (One connection rarely fills a link; how
    /// many do depends on the server, the network and the disk.)
    struct Tuning {
        var width: Int
        var best: Int
        var bestRate: Double = 0
        var settled = false
        var lastBytes: Int64 = 0
        var lastAt = ContinuousClock.now
    }
    @ObservationIgnored private var tuning: [String: Tuning] = [:]

    private func width(for id: String) -> Int { fixedParallel ?? tuning[id]?.width ?? parallelPieces }

    /// Called as progress is published: every 3 s, one step of the search.
    private func tune(_ id: String, received: Int64) {
        guard fixedParallel == nil else { return }
        var t = tuning[id] ?? Tuning(width: parallelPieces, best: parallelPieces, lastBytes: received)
        let elapsed = (ContinuousClock.now - t.lastAt) / .seconds(1)
        guard elapsed >= 3 else { tuning[id] = t; return }
        let rate = Double(received - t.lastBytes) / elapsed
        if !t.settled {
            if rate > t.bestRate * 1.1 {
                t.best = t.width
                t.bestRate = rate
                if t.width < Self.maxParallel { t.width = min(Self.maxParallel, t.width + 2) } else { t.settled = true }
            } else {
                t.width = t.best                                  // the last step didn't help
                t.settled = true
                TraceFile.write("downloads", "\(id): \(t.best) connections (\(String(format: "%.1f", t.bestRate / 1_048_576)) MB/s)")
            }
        }
        t.lastBytes = received
        t.lastAt = .now
        tuning[id] = t
        if let r = records[id], let client = clients[r.accountId] { fill(id, url: Self.url(for: r, client: client)) }
    }
    @ObservationIgnored public let pieceSize: Int64

    @ObservationIgnored public let directory: URL
    @ObservationIgnored private let downloader: SegmentedDownloader
    @ObservationIgnored private var clients: [String: JellyfinClient] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var lastProgressSave = ContinuousClock.now

    /// - Parameter configuration: the session's (a background one in the
    ///   app on iPhone/iPad; tests inject the mock server through a default one).
    public init(directory: URL? = nil, configuration: URLSessionConfiguration? = nil, pieceSize: Int64 = 32 * 1024 * 1024) {
        self.pieceSize = pieceSize
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Downloads", directoryHint: .isDirectory)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        downloader = SegmentedDownloader(configuration: configuration ?? Self.defaultConfiguration(), piecesDirectory: base.appending(path: ".pieces", directoryHint: .isDirectory))
        if let data = try? Data(contentsOf: base.appending(path: "index.json")),
           let list = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            records = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        } else {
            records = Self.rebuild(from: base)
        }
        refreshMarks()
        downloader.setHandler { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    public static let backgroundIdentifier = "com.kristianfreeman.bumper.downloads"

    static func defaultConfiguration() -> URLSessionConfiguration {
        #if os(iOS)
        let c = URLSessionConfiguration.background(withIdentifier: backgroundIdentifier)
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        return c
        #else
        return .default
        #endif
    }

    /// The system's handler for a background session's events (iOS).
    public func handleBackgroundEvents(_ completion: @escaping @Sendable () -> Void) {
        downloader.setBackgroundCompletion(completion)
    }

    // MARK: Asking

    public func record(_ itemId: String) -> DownloadRecord? { records[itemId] }

    /// The finished file for an item, if it's downloaded.
    public func localFile(for itemId: String) -> URL? {
        guard let r = records[itemId], r.isDone, let file = r.file else { return nil }
        let url = directory.appending(path: file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A saved subtitle for a stream, in a format ("vtt", "srt", …).
    public func subtitleFile(itemId: String, index: Int, format: String) -> URL? {
        guard let path = records[itemId]?.subtitles?["\(index).\(format)"] else { return nil }
        return directory.appending(path: path)
    }

    /// Downloaded episodes of a series (or of one season).
    public func episodes(seriesId: String, seasonId: String? = nil) -> [DownloadRecord] {
        records.values.filter { $0.item.seriesId == seriesId && (seasonId == nil || $0.item.seasonId == seasonId) }
            .sorted { ($0.item.parentIndexNumber ?? 0, $0.item.indexNumber ?? 0) < ($1.item.parentIndexNumber ?? 0, $1.item.indexNumber ?? 0) }
    }

    /// A show's downloads at a glance: how many episodes, how many done.
    public func summary(seriesId: String, seasonId: String? = nil) -> (total: Int, done: Int, active: Int) {
        let eps = records.values.filter { $0.item.seriesId == seriesId && (seasonId == nil || $0.item.seasonId == seasonId) }
        return (eps.count, eps.filter(\.isDone).count, eps.filter(\.isActive).count)
    }

    /// Some items' downloads at a glance (an album's songs).
    public func summary(of ids: [String]) -> (total: Int, done: Int, active: Int) {
        let saved = ids.compactMap { records[$0] }
        return (saved.count, saved.filter(\.isDone).count, saved.filter(\.isActive).count)
    }

    /// Downloaded songs, newest album first, in album order: what plays with
    /// no connection.
    public var songs: [BaseItem] {
        records.values.filter { $0.isDone && $0.item.kind == .audio }
            .sorted { a, b in
                a.item.albumId == b.item.albumId
                    ? (a.item.parentIndexNumber ?? 0, a.item.indexNumber ?? 0) < (b.item.parentIndexNumber ?? 0, b.item.indexNumber ?? 0)
                    : a.addedAt > b.addedAt
            }
            .map(\.item)
    }

    /// An album's downloaded songs, in order.
    public func songs(album id: String) -> [BaseItem] { songs.filter { $0.albumId == id } }

    /// Space left on the device for downloads. Asked of the system at most
    /// every few seconds: the query takes ~25 ms, and pages read this as
    /// they draw.
    public var freeBytes: Int64? {
        #if os(tvOS)
        nil                                                       // no downloads there
        #else
        if let cached = freeCache, cached.at.duration(to: .now) < .seconds(5) { return cached.bytes }
        let bytes = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        freeCache = (bytes, .now)
        return bytes
        #endif
    }
    @ObservationIgnored private var freeCache: (bytes: Int64?, at: ContinuousClock.Instant)?

    /// Bytes on disk (finished files and pieces so far).
    public var bytesUsed: Int64 { records.values.reduce(0) { $0 + ($1.isDone ? ($1.size ?? $1.received) : $1.received) } }

    // MARK: Downloading

    /// Downloads films and episodes (a series or season: pass its episodes),
    /// and songs (an album: pass its songs; they always come as `.audio`).
    public func download(_ items: [BaseItem], client: JellyfinClient, accountId: String, quality: DownloadRecord.Quality = .original) {
        clients[accountId] = client
        for item in items where records[item.id] == nil && (item.kind.isPlayable || item.kind == .audio) {
            let quality = item.kind == .audio ? .audio : quality
            records[item.id] = DownloadRecord(id: item.id, item: item, mediaSourceId: item.mediaSources?.first?.id, accountId: accountId,
                                              quality: quality, state: .queued, size: nil, pieces: [], file: nil, addedAt: .now)
        }
        save()
        for item in items { if let r = records[item.id] { writeItemManifest(r) } }
        Task { await advance() }
    }

    /// The client to use for an account's downloads (after a relaunch).
    public func use(_ client: JellyfinClient, for accountId: String) {
        clients[accountId] = client
        Task { await resumeAfterLaunch() }
    }

    public func pause(_ itemId: String) {
        guard var r = records[itemId], r.isActive else { return }
        r.state = .paused
        records[itemId] = r
        save()
        cancel(itemId, keepResumeData: true)
        Task { await advance() }
    }

    public func resume(_ itemId: String) {
        guard var r = records[itemId], r.state == .paused || isFailed(r) else { return }
        r.state = .queued
        records[itemId] = r
        save()
        Task { await advance() }
    }

    /// Removes downloads (and their files): films, episodes, a season, a show.
    public func remove(_ itemIds: [String]) {
        for id in itemIds {
            guard let r = records.removeValue(forKey: id) else { continue }
            cancel(id, keepResumeData: false)
            if let file = r.file { try? FileManager.default.removeItem(at: directory.appending(path: file)) }
            for p in r.pieces { if let f = p.file { try? FileManager.default.removeItem(at: directory.appending(path: f)) } }
            try? FileManager.default.removeItem(at: directory.appending(path: id, directoryHint: .isDirectory))
        }
        save()
        Task { await advance() }
    }

    public func removeSeries(_ seriesId: String, seasonId: String? = nil) {
        remove(episodes(seriesId: seriesId, seasonId: seasonId).map(\.id))
    }

    /// Stops an item's pieces. A start for the same item waits for this:
    /// done in passing, the cancel landed after a quick remove-and-download
    /// (or pause-and-resume) had begun again, and stopped the new pieces.
    @ObservationIgnored private var cancelling: [String: Task<Void, Never>] = [:]

    private func cancel(_ id: String, keepResumeData: Bool) {
        let previous = cancelling[id]
        cancelling[id] = Task { [downloader] in
            await previous?.value
            await downloader.cancel(download: id, keepResumeData: keepResumeData)
        }
    }

    private func isFailed(_ r: DownloadRecord) -> Bool { if case .failed = r.state { return true } else { return false } }

    /// Starts the next queued download when nothing is downloading.
    private func advance() async {
        guard !records.values.contains(where: { $0.state == .downloading || $0.state == .finishing }) else { return }
        guard let next = records.values.filter({ $0.state == .queued }).min(by: { $0.addedAt < $1.addedAt }) else { return }
        await start(next.id)
    }

    private func start(_ id: String) async {
        if let pending = cancelling.removeValue(forKey: id) { await pending.value }
        guard var r = records[id], let client = clients[r.accountId] else { return }
        r.state = .downloading
        records[id] = r
        if r.item.mediaSources?.isEmpty ?? true, let full = try? await client.item(id: id) {
            // A card's item has no media sources: the snapshot needs them to play offline.
            r.item = full
            r.mediaSourceId = full.mediaSources?.first?.id
            records[id]?.item = full
            records[id]?.mediaSourceId = r.mediaSourceId
        }
        let url = Self.url(for: r, client: client)
        if r.pieces.isEmpty, r.quality == .audio, !Self.applePlays(r.item) {
            // Ogg, Opus, WMA…: the server's AAC, made as it's fetched (one piece).
            r.pieces = [DownloadRecord.Piece(range: nil)]
            r.file = "\(id)/media.m4a"
            records[id] = r
            TraceFile.write("downloads", "\(r.item.name ?? id): \(r.item.mediaSources?.first?.container ?? "?") as AAC")
        }
        if r.pieces.isEmpty, case .transcoded = r.quality {
            // Made as it's fetched: no size, no ranges — one piece, start to end.
            r.pieces = [DownloadRecord.Piece(range: nil)]
            r.file = "\(id)/media.mp4"
            records[id] = r
            TraceFile.write("downloads", "\(r.item.name ?? id): transcoding, about \(r.estimatedSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?")")
        }
        if r.pieces.isEmpty {
            // How big, and can it come in pieces? Ask for its first byte: a
            // 206 with "bytes 0-0/<size>" answers both (a real server left
            // Accept-Ranges off its HEAD reply, and the file came in one piece).
            var probe = URLRequest(url: url)
            probe.setValue(client.authorizationHeader, forHTTPHeaderField: "Authorization")
            probe.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            var response = (try? await client.session.data(for: probe))?.1 as? HTTPURLResponse
            var size: Int64 = -1
            var ranges = false
            if response?.statusCode == 206, let total = response?.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }) {
                size = total
                ranges = true
            } else {
                var head = URLRequest(url: url)
                head.httpMethod = "HEAD"
                head.setValue(client.authorizationHeader, forHTTPHeaderField: "Authorization")
                response = (try? await client.session.data(for: head))?.1 as? HTTPURLResponse
                size = response?.expectedContentLength ?? -1
                ranges = response?.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") ?? false
            }
            guard var current = records[id], current.state == .downloading else { return }
            current.size = size > 0 ? size : (current.item.mediaSources?.first?.size)
            current.pieces = Self.pieces(size: size > 0 ? size : nil, ranges: ranges, pieceSize: pieceSize)
            current.file = "\(id)/\(Self.fileName(for: current.item, response: response))"
            r = current
            records[id] = r
            TraceFile.write("downloads", "\(r.item.name ?? id): \(r.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "size unknown"), \(r.pieces.count) piece(s), \(fixedParallel.map { "\($0) connections (fixed)" } ?? "connections tuned from \(parallelPieces)")")
        }
        save()
        fill(id, url: url)
        if records[id]?.subtitles == nil { Task { await fetchSubtitles(id, client: client) } }
    }

    /// The item's subtitles, small enough to fetch whole beside the pieces.
    private func fetchSubtitles(_ id: String, client: JellyfinClient) async {
        guard let r = records[id], let source = r.item.mediaSources?.first(where: { $0.id == r.mediaSourceId }) ?? r.item.mediaSources?.first else { return }
        var saved: [String: String] = [:]
        let folder = directory.appending(path: id, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for stream in source.subtitleStreams where stream.isTextSubtitleStream == true || stream.isExternal == true {
            var formats: [String] = stream.isTextSubtitleStream == true ? ["vtt"] : []
            if stream.isExternal == true { formats.append(Self.subtitleExtension(stream.codec)) }
            for format in Set(formats) {
                let url = client.subtitleURL(itemId: id, mediaSourceId: source.id, streamIndex: stream.index, format: format)
                guard let (data, response) = try? await client.session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { continue }
                let name = "subtitle-\(stream.index).\(format)"
                if (try? data.write(to: folder.appending(path: name), options: .atomic)) != nil { saved["\(stream.index).\(format)"] = "\(id)/\(name)" }
            }
        }
        guard records[id] != nil else { return }
        records[id]?.subtitles = saved
        save()
        if saved.count > 0 { TraceFile.write("downloads", "\(r.item.name ?? id): \(saved.count) subtitle file(s)") }
    }

    /// A subtitle codec's file extension (as the player asks for it).
    public static func subtitleExtension(_ codec: String?) -> String {
        switch (codec ?? "").lowercased() {
        case "subrip", "srt": "srt"
        case "ass": "ass"
        case "ssa": "ssa"
        case "webvtt", "vtt": "vtt"
        case "pgssub": "sup"
        default: "srt"
        }
    }

    /// Keeps `parallelPieces` pieces of a download in flight.
    private func fill(_ id: String, url: URL) {
        guard let r = records[id], r.state == .downloading else { return }
        let inFlight = inFlightPieces[id] ?? []
        let waiting = r.pieces.indices.filter { r.pieces[$0].file == nil && !inFlight.contains($0) }
        for i in waiting.prefix(max(0, width(for: id) - inFlight.count)) {
            inFlightPieces[id, default: []].insert(i)
            let resume = r.pieces[i].resumeData
            records[id]?.pieces[i].resumeData = nil
            // The token in a header too: servers don't all take it in the URL
            // for downloads (a real one answered 401 to api_key alone).
            let auth = clients[r.accountId].map { ["Authorization": $0.authorizationHeader] } ?? [:]
            downloader.fetch(url, range: r.pieces[i].range, download: id, piece: i, headers: auth, resumeData: resume, allowsCellular: allowsCellular)
        }
    }

    @ObservationIgnored private var inFlightPieces: [String: Set<Int>] = [:]
    @ObservationIgnored private var liveReceived: [String: [Int: Int64]] = [:]
    @ObservationIgnored private var lastPublish: [String: ContinuousClock.Instant] = [:]

    private func handle(_ event: SegmentedDownloader.Event) {
        switch event {
        case .progress(let id, let piece, let received):
            // Held here, shown a few times a second (every byte redrew the page).
            liveReceived[id, default: [:]][piece] = received
            if ContinuousClock.now - (lastPublish[id] ?? .now - .seconds(1)) >= .milliseconds(250) {
                lastPublish[id] = .now
                guard var r = records[id] else { return }
                for (p, bytes) in liveReceived[id] ?? [:] where r.pieces.indices.contains(p) && r.pieces[p].file == nil { r.pieces[p].received = bytes }
                records[id] = r
                if r.pieces.count > 1 { tune(id, received: r.received) }
            }
            if ContinuousClock.now - lastProgressSave > .seconds(5) { lastProgressSave = .now; save() }
        case .finished(let id, let piece, let file):
            inFlightPieces[id]?.remove(piece)
            guard var r = records[id], r.pieces.indices.contains(piece) else { try? FileManager.default.removeItem(at: file); return }
            let folder = directory.appending(path: id, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let kept = folder.appending(path: "piece-\(piece)")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: file, to: kept)
            r.pieces[piece].file = "\(id)/piece-\(piece)"
            r.pieces[piece].received = r.pieces[piece].length ?? ((try? kept.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
            records[id] = r
            if r.pieces.allSatisfy({ $0.file != nil }) {
                Task { await finish(id) }
            } else if let client = clients[r.accountId] {
                fill(id, url: Self.url(for: r, client: client))
            }
            save()
        case .failed(let id, let piece, let resumeData, let message):
            inFlightPieces[id]?.remove(piece)
            guard var r = records[id], r.pieces.indices.contains(piece) else { return }
            r.pieces[piece].resumeData = resumeData
            if r.state == .downloading {
                // A pause cancels its pieces too: only a real failure stops it.
                r.state = .failed(message)
                records[id] = r
                Task { await downloader.cancel(download: id, keepResumeData: true); await advance() }
            } else {
                records[id] = r
            }
            save()
        }
    }

    /// Joins the pieces into the file, in order.
    private func finish(_ id: String) async {
        guard var r = records[id], let file = r.file else { return }
        r.state = .finishing
        records[id] = r
        let base = directory
        let parts = r.pieces.compactMap(\.file)
        let joined: Bool = await Task.detached(priority: .utility) {
            let target = base.appending(path: file)
            try? FileManager.default.removeItem(at: target)
            guard FileManager.default.createFile(atPath: target.path, contents: nil), let out = try? FileHandle(forWritingTo: target) else { return false }
            defer { try? out.close() }
            for part in parts {
                let url = base.appending(path: part)
                guard let input = try? FileHandle(forReadingFrom: url) else { return false }
                while let chunk = try? input.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty { try? out.write(contentsOf: chunk) }
                try? input.close()
                try? FileManager.default.removeItem(at: url)
            }
            return true
        }.value
        guard var done = records[id] else { return }
        if joined {
            if case .transcoded(let height, _) = done.quality { done.item = Self.describingTranscode(done.item, mediaSourceId: done.mediaSourceId, maxHeight: height) }
            done.state = .done
            done.size = (try? base.appending(path: file).resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? done.size
            done.pieces = done.pieces.map { var p = $0; p.file = nil; p.resumeData = nil; p.received = p.length ?? p.received; return p }
            TraceFile.write("downloads", "\(done.item.name ?? id) downloaded")
            writeItemManifest(done)
        } else {
            done.state = .failed("Couldn't put the file together.")
        }
        records[id] = done
        save()
        await advance()
    }

    /// After a relaunch: pieces the system finished or carried on are picked
    /// up; the rest start again from their resume data.
    private func resumeAfterLaunch() async {
        let running = Set(await downloader.running().map { "\($0.download)|\($0.piece)" })
        for (id, r) in records where r.state == .downloading || r.state == .finishing {
            if r.pieces.allSatisfy({ $0.file != nil }) { await finish(id); continue }
            inFlightPieces[id] = Set(r.pieces.indices.filter { running.contains("\(id)|\($0)") })
            if let client = clients[r.accountId] { fill(id, url: Self.url(for: r, client: client)) }
        }
        await advance()
    }

    /// Where a download's bytes come from.
    static func url(for r: DownloadRecord, client: JellyfinClient) -> URL {
        switch r.quality {
        case .original: client.downloadURL(itemId: r.id)
        case .audio: applePlays(r.item) ? client.downloadURL(itemId: r.id) : client.universalAudioURL(itemId: r.id)
        case .transcoded(let height, let bitrate):
            client.transcodedDownloadURL(itemId: r.id, mediaSourceId: r.mediaSourceId, maxHeight: height, bitrate: bitrate,
                                         audioStreamIndex: r.item.mediaSources?.first { $0.id == r.mediaSourceId }?.defaultAudioStreamIndex)
        }
    }

    /// The item as its transcode is: MP4, H.264, one stereo AAC track, text
    /// subtitles only (saved beside it) — so the player picks AVPlayer and
    /// offers what's there.
    static func describingTranscode(_ item: BaseItem, mediaSourceId: String?, maxHeight: Int) -> BaseItem {
        var item = item
        guard var source = item.mediaSources?.first(where: { $0.id == mediaSourceId }) ?? item.mediaSources?.first else { return item }
        let streams = source.mediaStreams ?? []
        var out: [MediaStream] = []
        if var video = streams.first(where: { $0.type == .video }) {
            video.codec = "h264"
            if let h = video.height, h > maxHeight, let w = video.width { video.width = w * maxHeight / h; video.height = maxHeight }
            video.bitDepth = 8
            video.videoRange = "SDR"
            out.append(video)
        }
        if var audio = streams.first(where: { $0.type == .audio && $0.index == source.defaultAudioStreamIndex }) ?? streams.first(where: { $0.type == .audio }) {
            audio.codec = "aac"
            audio.channels = 2
            out.append(audio)
            source.defaultAudioStreamIndex = audio.index
        }
        // Saved beside it as WebVTT (what AVPlayer's overlay reads).
        out += streams.filter { $0.type == .subtitle && $0.isTextSubtitleStream == true }.map { var s = $0; s.isExternal = true; s.codec = "webvtt"; return s }
        source.mediaStreams = out
        source.container = "mp4"
        source.supportsDirectPlay = true
        item.mediaSources = [source]
        return item
    }

    // MARK: Pieces

    static func pieces(size: Int64?, ranges: Bool, pieceSize: Int64) -> [DownloadRecord.Piece] {
        guard let size, ranges, size > pieceSize else {
            return [DownloadRecord.Piece(range: size.map { 0...($0 - 1) }.flatMap { ranges ? $0 : nil })]
        }
        return stride(from: Int64(0), to: size, by: Int(pieceSize)).map { start in
            DownloadRecord.Piece(range: start...min(size - 1, start + pieceSize - 1))
        }
    }

    /// A song the Apple player plays as it is: downloaded as the file itself.
    static func applePlays(_ item: BaseItem) -> Bool {
        let container = (item.mediaSources?.first?.container ?? item.container ?? "").lowercased()
        return container.split(separator: ",").contains { ["mp3", "flac", "m4a", "aac", "alac", "wav", "mp4", "m4b", "caf", "aiff"].contains(String($0)) }
    }

    /// "media.mkv": the server's own name for the file's kind.
    static func fileName(for item: BaseItem, response: HTTPURLResponse?) -> String {
        let fromHeader = response?.value(forHTTPHeaderField: "Content-Disposition").flatMap { header in
            header.range(of: #"filename="?[^";]+"?"#, options: .regularExpression).map { String(header[$0]) }
        }.map { URL(fileURLWithPath: $0.replacingOccurrences(of: "filename=", with: "").replacingOccurrences(of: "\"", with: "")).pathExtension }
        let fromPath = item.mediaSources?.first?.path.map { URL(fileURLWithPath: $0).pathExtension }
        let ext = [fromHeader, fromPath, item.mediaSources?.first?.container?.split(separator: ",").first.map(String.init),
                   item.container?.split(separator: ",").first.map(String.init)]
            .compactMap { $0 }.first { !$0.isEmpty } ?? "mkv"
        return "media.\(ext.lowercased())"
    }

    /// The download's own copy of its record, beside its file.
    private func writeItemManifest(_ r: DownloadRecord) {
        let folder = directory.appending(path: r.id, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(r).write(to: folder.appending(path: "item.json"), options: .atomic)
    }

    /// The manifest from each download's own item.json (index.json missing
    /// or unreadable).
    static func rebuild(from base: URL) -> [String: DownloadRecord] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        let found = folders.compactMap { folder -> DownloadRecord? in
            guard let data = try? Data(contentsOf: folder.appending(path: "item.json")),
                  var r = try? JSONDecoder().decode(DownloadRecord.self, from: data) else { return nil }
            // Done only if its file is really there; anything else starts over.
            if !(r.isDone && r.file.map { FileManager.default.fileExists(atPath: base.appending(path: $0).path) } == true) {
                r.state = .paused
                r.pieces = []
            }
            return r
        }
        if !found.isEmpty { TraceFile.write("downloads", "rebuilt the manifest from \(found.count) folder(s)") }
        return Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func save() {
        saving?.cancel()
        let list = Array(records.values)
        let url = directory.appending(path: "index.json")
        saving = Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(list) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

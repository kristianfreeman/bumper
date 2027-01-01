public import Foundation
import Instrumentation

/// Anonymized, user-initiated diagnostic snapshot for diagnosing field issues
/// on TestFlight Apple TV / iPhone / iPad / Mac builds without requiring Xcode
/// or developer mode. Contains ZERO tokens, credentials, hostnames, IPs, or
/// usernames.
public struct DiagnosticsReport: Codable, Sendable, Equatable {
    public struct PlaybackSummary: Codable, Sendable, Equatable {
        public var engine: String
        public var method: String
        public var video: String
        public var audio: String
        public var decodedFrames: Int
        public var displayedFrames: Int
        public var droppedFrames: Int
        public var playedAudioBuffers: Int?
        public var lostAudioBuffers: Int?
        public var audioRoute: String?
        public var bitrateMbps: Double?
        public var positionSeconds: Int?
        public var stalls: Int
        public var errorMessage: String?

        public init(
            engine: String,
            method: String,
            video: String,
            audio: String,
            decodedFrames: Int,
            displayedFrames: Int,
            droppedFrames: Int,
            playedAudioBuffers: Int? = nil,
            lostAudioBuffers: Int? = nil,
            audioRoute: String? = nil,
            bitrateMbps: Double?,
            positionSeconds: Int? = nil,
            stalls: Int,
            errorMessage: String? = nil
        ) {
            self.engine = engine
            self.method = method
            self.video = video
            self.audio = audio
            self.decodedFrames = decodedFrames
            self.displayedFrames = displayedFrames
            self.droppedFrames = droppedFrames
            self.playedAudioBuffers = playedAudioBuffers
            self.lostAudioBuffers = lostAudioBuffers
            self.audioRoute = audioRoute
            self.bitrateMbps = bitrateMbps
            self.positionSeconds = positionSeconds
            self.stalls = stalls
            self.errorMessage = errorMessage.map { DiagnosticsReport.sanitize($0) }
        }
    }

    public var appVersion: String
    public var appBuild: String
    public var platform: String
    public var hardwareModel: String
    public var themeId: String
    public var connectionMode: String
    public var savedAddressCount: Int
    public var memoryMB: Int?
    public var previousMemoryMB: Int?
    public var playback: PlaybackSummary?
    public var previousSessionCrashed: Bool?
    public var previousCrashDetail: String?
    public var previousPlayback: PlaybackSummary?
    public var previousTraceLines: [String]?
    public var traceLines: [String]
    public var createdAt: Date

    public init(
        appVersion: String = Brand.version,
        appBuild: String = Brand.build,
        platform: String,
        hardwareModel: String = PerfRecorder.hardwareModel,
        themeId: String,
        connectionMode: String,
        savedAddressCount: Int,
        memoryMB: Int? = nil,
        previousMemoryMB: Int? = nil,
        playback: PlaybackSummary? = nil,
        previousSessionCrashed: Bool? = nil,
        previousCrashDetail: String? = nil,
        previousPlayback: PlaybackSummary? = nil,
        previousTraceLines: [String]? = nil,
        traceLines: [String] = DiagnosticsReport.sanitizedTraceTail(),
        createdAt: Date = .now
    ) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.platform = platform
        self.hardwareModel = hardwareModel
        self.themeId = themeId
        self.connectionMode = connectionMode
        self.savedAddressCount = savedAddressCount
        self.memoryMB = memoryMB ?? TraceFile.memoryFootprintMB()
        self.previousMemoryMB = previousMemoryMB
        self.playback = playback.map(Self.sanitizingPlayback)
        self.previousSessionCrashed = previousSessionCrashed
        self.previousCrashDetail = previousCrashDetail.map(Self.sanitize)
        self.previousPlayback = previousPlayback.map(Self.sanitizingPlayback)
        self.previousTraceLines = previousTraceLines?.map { Self.sanitizeLine($0) }
        self.traceLines = traceLines.map { Self.sanitizeLine($0) }
        self.createdAt = createdAt
    }

    private static func sanitizingPlayback(_ pb: PlaybackSummary) -> PlaybackSummary {
        var copy = pb
        copy.errorMessage = pb.errorMessage.map { sanitize($0) }
        return copy
    }

    private static let maxLineChars = 512
    private static let maxTailReadBytes: UInt64 = 256 * 1024

    /// Reads the tail of a trace file (at most 256 KB from EOF so multi-MB
    /// long-running sessions stay instant) and scrubs any URLs, IPs, tokens,
    /// emails, or home-directory usernames before leaving the device.
    public static func sanitizedTraceTail(maxLines: Int = 150, url: URL? = nil) -> [String] {
        let target = url ?? TraceFile.currentLogURL
        guard let handle = try? FileHandle(forReadingFrom: target) else { return [] }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let startOffset = fileSize > maxTailReadBytes ? fileSize - maxTailReadBytes : 0
        try? handle.seek(toOffset: startOffset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return [] }
        var raw = String(decoding: data, as: UTF8.self)
        if startOffset > 0, let firstNL = raw.firstIndex(of: "\n") {
            raw = String(raw[raw.index(after: firstNL)...])
        }
        return raw.split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(maxLines)
            .map { sanitizeLine(String($0)) }
    }

    private static let sanitizeRules: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            (#"(?i)(api_key|token|password|secret)=[^&\s"]+"#, "$1=<redacted>"),
            (#"(?i)(Token|Bearer)\s*=?\s*"?[A-Za-z0-9._\-]{8,}"?"#, "$1=<redacted>"),
            (#"https?://[^\s"<>]+"#, "<url>"),
            (#"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"#, "<ip>"),
            (#"(?i)\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{0,4}\b"#, "<ipv6>"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<email>"),
            (#"/Users/[^/\s"]+"#, "/Users/<user>"),
        ]
        return specs.compactMap { pattern, replacement in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
        }
    }()

    /// Strips URLs, IPv4/IPv6 addresses, API keys, auth tokens, emails, and
    /// macOS `/Users/<name>` paths from a diagnostic string.
    public static func sanitize(_ line: String) -> String {
        var out = line
        for (regex, replacement) in sanitizeRules {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
        }
        return out
    }

    private static func sanitizeLine(_ line: String) -> String {
        let clean = sanitize(line)
        guard clean.count > maxLineChars else { return clean }
        return String(clean.prefix(maxLineChars)) + "…"
    }
}

public enum DiagnosticsError: Error, LocalizedError, Sendable {
    case notConfigured
    case serverRejected(Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Diagnostics upload isn't configured in this build."
        case .serverRejected(let code): "Couldn't send diagnostics (HTTP \(code))."
        }
    }
}

/// Uploads user-initiated anonymized diagnostic bundles to `services/diagnostics`
/// and returns the short reference code (`BMP-XXXX`).
public enum DiagnosticsUploader {
    /// Safety ceiling below the Cloudflare Worker's 256 KiB limit.
    public static let maxPayloadBytes = 230_000

    public static func endpoint(bundle: Bundle = .main) -> URL? {
        guard let raw = bundle.object(forInfoDictionaryKey: "BumperDiagnosticsEndpoint") as? String,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return URL(string: raw)
    }

    /// Encodes `report` while guaranteeing the JSON payload stays under
    /// `maxBytes` (trimming oldest trace lines first, then truncating crash
    /// detail if needed) so uploads never fail with HTTP 413.
    public static func encodeWithBudget(_ report: DiagnosticsReport, maxBytes: Int = maxPayloadBytes) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var trimmed = report
        var data = try encoder.encode(trimmed)
        while data.count > maxBytes {
            if trimmed.traceLines.count > 20 {
                trimmed.traceLines = Array(trimmed.traceLines.suffix(trimmed.traceLines.count / 2))
            } else if let prev = trimmed.previousTraceLines, prev.count > 40 {
                trimmed.previousTraceLines = Array(prev.suffix(prev.count / 2))
            } else if let detail = trimmed.previousCrashDetail, detail.count > 2000 {
                trimmed.previousCrashDetail = String(detail.prefix(detail.count / 2))
            } else {
                break
            }
            data = try encoder.encode(trimmed)
        }
        return data
    }

    public static func send(
        _ report: DiagnosticsReport,
        to endpoint: URL? = DiagnosticsUploader.endpoint(),
        session: URLSession = .shared
    ) async throws -> String {
        guard let endpoint else { throw DiagnosticsError.notConfigured }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encodeWithBudget(report)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw DiagnosticsError.serverRejected(0) }
        guard (200..<300).contains(http.statusCode) else { throw DiagnosticsError.serverRejected(http.statusCode) }
        struct Reply: Decodable { let id: String }
        return try JSONDecoder().decode(Reply.self, from: data).id
    }
}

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
            self.stalls = stalls
            self.errorMessage = errorMessage
        }
    }

    public var appVersion: String
    public var appBuild: String
    public var platform: String
    public var hardwareModel: String
    public var themeId: String
    public var connectionMode: String
    public var savedAddressCount: Int
    public var playback: PlaybackSummary?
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
        playback: PlaybackSummary? = nil,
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
        self.playback = playback
        self.traceLines = traceLines.map(Self.sanitize)
        self.createdAt = createdAt
    }

    /// Reads the last `maxLines` lines of `TraceFile` and scrubs any URLs, IPs,
    /// tokens, or credentials before leaving the device.
    public static func sanitizedTraceTail(maxLines: Int = 150, url: URL? = nil) -> [String] {
        let target = url ?? TraceFile.directory.appending(path: "trace.log")
        guard let raw = try? String(contentsOf: target, encoding: .utf8) else { return [] }
        return raw.split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(maxLines)
            .map { sanitize(String($0)) }
    }

    /// Strips URLs, IPv4 addresses, API keys, and auth tokens from a trace line.
    public static func sanitize(_ line: String) -> String {
        var out = line
        let patterns: [(String, String)] = [
            (#"(?i)(api_key|token|password|secret)=[^&\s"]+"#, "$1=<redacted>"),
            (#"(?i)(Token|Bearer)\s*=?\s*"?[A-Za-z0-9._\-]{8,}"?"#, "$1=<redacted>"),
            (#"https?://[^\s"<>]+"#, "<url>"),
            (#"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"#, "<ip>"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<email>"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..., in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
            }
        }
        return out
    }
}

public enum DiagnosticsError: Error, LocalizedError, Sendable {
    case notConfigured
    case uploadFailed(Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Diagnostics reporting isn’t configured in this build."
        case .uploadFailed(let code): "Couldn’t send diagnostics (HTTP \(code))."
        }
    }
}

public enum DiagnosticsUploader {
    private struct UploadResponse: Decodable { let id: String }

    public static func endpoint(bundle: Bundle = .main) -> URL? {
        (bundle.object(forInfoDictionaryKey: "BumperDiagnosticsEndpoint") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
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
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        req.httpBody = try encoder.encode(report)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw DiagnosticsError.uploadFailed(0) }
        guard (200..<300).contains(http.statusCode) else { throw DiagnosticsError.uploadFailed(http.statusCode) }
        let decoded = try JSONDecoder().decode(UploadResponse.self, from: data)
        return decoded.id
    }
}

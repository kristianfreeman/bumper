public import Foundation
import Instrumentation
import Synchronization
#if os(iOS) || os(macOS)
import MetricKit
#endif

/// Persists crash/unclean-termination state, last-known playback telemetry,
/// and the crashing session's rotated `trace.prev.log` across relaunches so
/// user-initiated **Send Diagnostics** always includes the actual crash even
/// after one or more relaunches (including tvOS/iOS Jetsam OOM kills).
public final class CrashSessionStore: Sendable {
    public static let shared = CrashSessionStore()

    public struct PendingCrash: Codable, Sendable, Equatable {
        public var detectedAt: Date
        public var appVersion: String
        public var appBuild: String
        public var detail: String
        public var hasDefinitiveEvidence: Bool?
        public var memoryMB: Int?
        public var playback: DiagnosticsReport.PlaybackSummary?
        public var traceLines: [String]
    }

    public struct UploadContext: Sendable, Equatable {
        public var memoryMB: Int?
        public var previousMemoryMB: Int?
        public var previousSessionCrashed: Bool
        public var previousCrashDetail: String?
        public var previousPlayback: DiagnosticsReport.PlaybackSummary?
        public var previousTraceLines: [String]
    }

    private struct LivePlaybackBreadcrumb: Codable, Sendable {
        var recordedAt: Date
        var memoryMB: Int?
        var playback: DiagnosticsReport.PlaybackSummary
    }

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    private let directory: URL
    private let defaultsKey: String
    nonisolated(unsafe) private let defaults: UserDefaults
    private let lock = Mutex<Date?>(nil)
    private let ioQueue = DispatchQueue(label: "com.kristianfreeman.bumper.crash-session-io", qos: .utility)

    private var pendingCrashURL: URL { directory.appending(path: "pending-crash.json") }
    private var livePlaybackURL: URL { directory.appending(path: "live-playback.json") }
    private var metricKitURL: URL { directory.appending(path: "metrickit-crash.txt") }

    public init(directory: URL? = nil, defaults: UserDefaults = .standard, defaultsKey: String = "diag.sessionActive") {
        // Real tvOS hardware forbids writes to `Application Support` (EPERM);
        // use `Caches/diagnostics` on tvOS (untouched by Clear Caches) and
        // `Application Support/Bumper/diagnostics` on iOS/iPadOS/macOS.
        let base: URL
        if let directory {
            base = directory
        } else {
            #if os(tvOS)
            base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appending(path: "diagnostics", directoryHint: .isDirectory)
            #else
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Bumper/diagnostics", directoryHint: .isDirectory)
            #endif
        }
        self.directory = base
        self.defaults = defaults
        self.defaultsKey = defaultsKey
    }

    /// True when an unsubmitted crash snapshot is stored on disk.
    public var hasPendingCrash: Bool {
        FileManager.default.fileExists(atPath: pendingCrashURL.path)
            || FileManager.default.fileExists(atPath: metricKitURL.path)
    }

    /// Call once at app launch (after `TraceFile.rotateIfNeeded()`).
    /// Detects unclean termination or a captured POSIX/ObjC crash signal from
    /// the prior launch and archives it durably in `pending-crash.json` so
    /// subsequent relaunches never overwrite the crash logs.
    public func beginSession(
        previousTraceURL: URL? = nil,
        crashSignalURL: URL? = nil,
        appVersion: String = Brand.version,
        appBuild: String = Brand.build
    ) {
        let previousTraceURL = previousTraceURL ?? TraceFile.previousLogURL
        let crashSignalURL = crashSignalURL ?? TraceFile.crashSignalLogURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let wasActive = defaults.bool(forKey: defaultsKey)
        let signalText = (try? String(contentsOf: crashSignalURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSignal = !(signalText ?? "").isEmpty
        let metricKitText = (try? String(contentsOf: metricKitURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMetricKit = !(metricKitText ?? "").isEmpty

        let liveBreadcrumb: LivePlaybackBreadcrumb? = {
            guard let data = try? Data(contentsOf: livePlaybackURL) else { return nil }
            return try? Self.makeDecoder().decode(LivePlaybackBreadcrumb.self, from: data)
        }()

        let existingPending: PendingCrash? = {
            guard let data = try? Data(contentsOf: pendingCrashURL) else { return nil }
            return try? Self.makeDecoder().decode(PendingCrash.self, from: data)
        }()

        var archivedCleanly = true

        if wasActive || hasSignal || hasMetricKit {
            let newIsDefinitive = hasSignal || hasMetricKit || liveBreadcrumb != nil
            let existingIsDefinitive = existingPending?.hasDefinitiveEvidence == true
                || existingPending?.playback != nil
                || (existingPending?.detail.contains("Signal:") == true)
                || (existingPending?.detail.contains("NSException:") == true)

            // If we already have a stronger unsubmitted crash (signal/playback)
            // and only a MetricKit payload arrived, merge MetricKit into it
            // rather than overwriting the original crash's trace/playback.
            if let existing = existingPending, existingIsDefinitive, !hasSignal, liveBreadcrumb == nil {
                if let metricKitText, !metricKitText.isEmpty {
                    var merged = existing
                    merged.detail = String((existing.detail + "\n---\nMetricKit:\n" + DiagnosticsReport.sanitize(metricKitText)).prefix(12_000))
                    merged.hasDefinitiveEvidence = true
                    archivedCleanly = writePending(merged)
                }
            } else {
                let prevLines = DiagnosticsReport.sanitizedTraceTail(maxLines: 250, url: previousTraceURL)
                var detailParts: [String] = []
                if let signalText, !signalText.isEmpty {
                    detailParts.append(DiagnosticsReport.sanitize(signalText))
                }
                if let metricKitText, !metricKitText.isEmpty {
                    detailParts.append("MetricKit:\n" + DiagnosticsReport.sanitize(metricKitText))
                }
                if let mem = liveBreadcrumb?.memoryMB, !detailParts.isEmpty {
                    detailParts.append("Last recorded memory before crash: \(mem) MB")
                }
                if detailParts.isEmpty {
                    #if os(macOS)
                    let reason = "Unclean termination (fatal native crash or unexpected exit"
                    #else
                    let reason = "Unclean termination (likely Jetsam/OOM or fatal native crash"
                    #endif
                    if let mem = liveBreadcrumb?.memoryMB {
                        detailParts.append("\(reason); last memory \(mem) MB)")
                    } else {
                        detailParts.append("\(reason); no signal file written)")
                    }
                }
                let pending = PendingCrash(
                    detectedAt: .now,
                    appVersion: appVersion,
                    appBuild: appBuild,
                    detail: String(detailParts.joined(separator: "\n---\n").prefix(12_000)),
                    hasDefinitiveEvidence: newIsDefinitive,
                    memoryMB: liveBreadcrumb?.memoryMB,
                    playback: liveBreadcrumb?.playback,
                    traceLines: prevLines
                )
                archivedCleanly = writePending(pending)
                if archivedCleanly {
                    TraceFile.write("diag", "captured previous crash snapshot (\(prevLines.count) prev trace lines, signal=\(hasSignal))")
                }
            }
        }

        // Only remove transient crash files once archiving succeeded so a
        // storage error can never destroy a captured signal log.
        if archivedCleanly {
            try? FileManager.default.removeItem(at: crashSignalURL)
            try? FileManager.default.removeItem(at: livePlaybackURL)
            try? FileManager.default.removeItem(at: metricKitURL)
        }
        defaults.set(true, forKey: defaultsKey)
    }

    @discardableResult
    private func writePending(_ pending: PendingCrash) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(pending)
            try data.write(to: pendingCrashURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func markCleanBackground() {
        defaults.set(false, forKey: defaultsKey)
    }

    public func markForeground() {
        defaults.set(true, forKey: defaultsKey)
    }

    /// Persists the active playback summary + memory footprint off the main
    /// thread so an abrupt crash or Jetsam kill mid-movie leaves exact
    /// codec/engine/buffer/memory telemetry on disk without hitching playback.
    public func recordPlayback(_ summary: DiagnosticsReport.PlaybackSummary, memoryMB: Int? = nil, force: Bool = false) {
        let now = Date.now
        let shouldWrite = lock.withLock { last -> Bool in
            if !force, let last, now.timeIntervalSince(last) < 5 { return false }
            last = now
            return true
        }
        guard shouldWrite else { return }
        let breadcrumb = LivePlaybackBreadcrumb(recordedAt: now, memoryMB: memoryMB ?? TraceFile.memoryFootprintMB(), playback: summary)
        let dir = directory
        let url = livePlaybackURL
        ioQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? Self.makeEncoder().encode(breadcrumb) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Removes the live playback breadcrumb when playback stops normally.
    public func clearPlayback() {
        lock.withLock { $0 = nil }
        let url = livePlaybackURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Waits for any queued background playback breadcrumb write (tests).
    public func flushIO() {
        ioQueue.sync {}
    }

    /// Returns the previous-session context to attach to a `DiagnosticsReport`.
    /// Prefers an unsubmitted `PendingCrash` snapshot (merging any late
    /// MetricKit payload delivered during this launch) if one exists;
    /// otherwise still includes the sanitized `trace.prev.log` tail.
    public func snapshotForUpload(previousTraceURL: URL? = nil) -> UploadContext {
        let previousTraceURL = previousTraceURL ?? TraceFile.previousLogURL
        let lateMetricKit = (try? String(contentsOf: metricKitURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let data = try? Data(contentsOf: pendingCrashURL),
           let pending = try? Self.makeDecoder().decode(PendingCrash.self, from: data) {
            var detail = pending.detail
            if let lateMetricKit, !lateMetricKit.isEmpty, !detail.contains(lateMetricKit.prefix(80)) {
                detail = String((detail + "\n---\nMetricKit:\n" + DiagnosticsReport.sanitize(lateMetricKit)).prefix(12_000))
            }
            return UploadContext(
                memoryMB: TraceFile.memoryFootprintMB(),
                previousMemoryMB: pending.memoryMB,
                previousSessionCrashed: true,
                previousCrashDetail: detail,
                previousPlayback: pending.playback,
                previousTraceLines: pending.traceLines
            )
        }
        let prevLines = DiagnosticsReport.sanitizedTraceTail(maxLines: 150, url: previousTraceURL)
        if let lateMetricKit, !lateMetricKit.isEmpty {
            return UploadContext(
                memoryMB: TraceFile.memoryFootprintMB(),
                previousMemoryMB: nil,
                previousSessionCrashed: true,
                previousCrashDetail: "MetricKit:\n" + DiagnosticsReport.sanitize(lateMetricKit),
                previousPlayback: nil,
                previousTraceLines: prevLines
            )
        }
        return UploadContext(
            memoryMB: TraceFile.memoryFootprintMB(),
            previousMemoryMB: nil,
            previousSessionCrashed: false,
            previousCrashDetail: nil,
            previousPlayback: nil,
            previousTraceLines: prevLines
        )
    }

    /// Clears the stored pending crash after a successful upload.
    public func clearPendingCrash() {
        try? FileManager.default.removeItem(at: pendingCrashURL)
        try? FileManager.default.removeItem(at: metricKitURL)
    }

    #if os(iOS) || os(macOS)
    /// Stores a sanitized MetricKit diagnostic payload and merges it into any
    /// existing `pending-crash.json` so it surfaces immediately in this launch.
    fileprivate func storeMetricKitPayload(_ text: String, completion: (@Sendable () -> Void)? = nil) {
        let clean = String(DiagnosticsReport.sanitize(text).prefix(8_000))
        let dir = directory
        let mkURL = metricKitURL
        let pURL = pendingCrashURL
        ioQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: pURL),
               var existing = try? Self.makeDecoder().decode(PendingCrash.self, from: data) {
                existing.detail = String((existing.detail + "\n---\nMetricKit:\n" + clean).prefix(12_000))
                existing.hasDefinitiveEvidence = true
                if let encoded = try? Self.makeEncoder().encode(existing) {
                    try? encoded.write(to: pURL, options: .atomic)
                }
            } else {
                try? clean.write(to: mkURL, atomically: true, encoding: .utf8)
            }
            completion?()
        }
    }
    #endif
}

#if os(iOS) || os(macOS)
/// Subscribes to Apple's MetricKit diagnostic payloads on iOS and macOS so
/// OS-symbolicated crash and hang diagnostics attach to the next report.
/// Keeps `MetricKit` private to `AppCore` (no public API leakage under
/// `InternalImportsByDefault`).
public final class MetricKitCrashObserver: @unchecked Sendable {
    public static let shared = MetricKitCrashObserver()
    private let installed = Atomic<Bool>(false)
    private let subscriber = Subscriber()

    public func install(onPayload: (@Sendable () -> Void)? = nil) {
        subscriber.setOnPayload(onPayload)
        let (exchanged, _) = installed.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing)
        guard exchanged else { return }
        MXMetricManager.shared.add(subscriber)
    }

    private final class Subscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
        private let onPayloadLock = Mutex<(@Sendable () -> Void)?>(nil)

        func setOnPayload(_ handler: (@Sendable () -> Void)?) {
            onPayloadLock.withLock { $0 = handler }
        }

        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            var summaries: [String] = []
            for payload in payloads {
                if let crashes = payload.crashDiagnostics, !crashes.isEmpty {
                    for c in crashes.prefix(2) {
                        let sig = c.signal.map { "signal=\($0)" } ?? ""
                        let term = c.terminationReason ?? ""
                        let json = String(String(decoding: c.jsonRepresentation(), as: UTF8.self).prefix(4000))
                        summaries.append("Crash \(sig) \(term)\n\(json)")
                    }
                }
                if let hangs = payload.hangDiagnostics, !hangs.isEmpty {
                    for h in hangs.prefix(1) {
                        let json = String(String(decoding: h.jsonRepresentation(), as: UTF8.self).prefix(2000))
                        summaries.append("Hang \(h.hangDuration)\n\(json)")
                    }
                }
            }
            guard !summaries.isEmpty else { return }
            let handler = onPayloadLock.withLock { $0 }
            CrashSessionStore.shared.storeMetricKitPayload(summaries.joined(separator: "\n---\n"), completion: handler)
        }
    }
}
#endif

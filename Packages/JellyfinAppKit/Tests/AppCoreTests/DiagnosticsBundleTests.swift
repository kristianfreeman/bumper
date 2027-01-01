import Foundation
@testable import AppCore
import Instrumentation
import Testing

@Suite("Diagnostics bundle")
struct DiagnosticsBundleTests {
    @Test func sanitizeScrubsURLsIPsTokensEmailsIPv6AndUserPaths() {
        let raw = #"connect https://home.kristian.io:8096/Items?api_key=abc123secret from 192.168.1.50:8096 ipv6 fe80:0:0:0:1:2:3:4 Token="deadbeefcafebabe" user@example.com /Users/kristian/Library/Caches"#
        let clean = DiagnosticsReport.sanitize(raw)
        #expect(!clean.contains("kristian.io"))
        #expect(!clean.contains("abc123secret"))
        #expect(!clean.contains("192.168.1.50"))
        #expect(!clean.contains("fe80:0:0:0"))
        #expect(!clean.contains("deadbeefcafebabe"))
        #expect(!clean.contains("user@example.com"))
        #expect(!clean.contains("/Users/kristian"))
        #expect(clean.contains("<url>"))
        #expect(clean.contains("<ip>"))
        #expect(clean.contains("<ipv6>"))
        #expect(clean.contains("<email>"))
        #expect(clean.contains("/Users/<user>"))
    }

    @Test func reportRoundTripsJSONCleanlyAndSanitizesErrorMessage() throws {
        let report = DiagnosticsReport(
            platform: "tvOS",
            themeId: "bumper",
            connectionMode: "remote",
            savedAddressCount: 2,
            memoryMB: 140,
            previousMemoryMB: 495,
            playback: .init(
                engine: "VLCKit", method: "Direct Play", video: "HEVC 4K", audio: "EAC3 5.1",
                decodedFrames: 120, displayedFrames: 0, droppedFrames: 0, bitrateMbps: 14.2, positionSeconds: 139, stalls: 0,
                errorMessage: "Failed opening https://secret.example.com/Videos/1/stream?api_key=topsecret"
            ),
            previousSessionCrashed: true,
            previousCrashDetail: "Signal: SIGSEGV at /Users/alice/foo",
            traceLines: ["1.000 [vlc] opened https://secret.example.com/Videos/1/stream?api_key=topsecret"]
        )
        #expect(report.traceLines[0].contains("<url>"))
        #expect(!report.traceLines[0].contains("topsecret"))
        #expect(report.playback?.errorMessage?.contains("<url>") == true)
        #expect(report.playback?.errorMessage?.contains("topsecret") == false)
        #expect(report.previousCrashDetail?.contains("/Users/<user>") == true)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(report)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(DiagnosticsReport.self, from: data)
        #expect(decoded.playback?.displayedFrames == 0)
        #expect(decoded.playback?.positionSeconds == 139)
        #expect(decoded.memoryMB == 140)
        #expect(decoded.previousMemoryMB == 495)
        #expect(decoded.previousSessionCrashed == true)
        #expect(decoded.connectionMode == "remote")
    }

    @Test func traceFileRotatesPreviousLogAndClearsStaleOnEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "trace-rotate-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let current = dir.appending(path: "trace.log")
        let previous = dir.appending(path: "trace.prev.log")
        try "1.000 [vlc] playing movie\n".write(to: current, atomically: true, encoding: .utf8)

        TraceFile.rotateIfNeeded(in: dir)
        #expect(!FileManager.default.fileExists(atPath: current.path))
        #expect(try String(contentsOf: previous, encoding: .utf8).contains("playing movie"))

        // If the next launch writes nothing (no trace.log), rotating clears stale trace.prev.log.
        TraceFile.rotateIfNeeded(in: dir)
        #expect(!FileManager.default.fileExists(atPath: previous.path))
    }

    @Test func crashSessionStorePersistsCrashAcrossRelaunchesAndNeverOverwritesStrongEvidence() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "crash-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "crash-store-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CrashSessionStore(directory: dir, defaults: defaults)
        let prevTrace = dir.appending(path: "trace.prev.log")
        let signalLog = dir.appending(path: "crash-signal.log")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Launch 1: clean startup, start playback, record breadcrumb, then simulate crash.
        store.beginSession(previousTraceURL: prevTrace, crashSignalURL: signalLog)
        #expect(!store.hasPendingCrash)
        let pb = DiagnosticsReport.PlaybackSummary(
            engine: "VLCKit", method: "Direct Play", video: "h264 1920x1080", audio: "eac3 6ch",
            decodedFrames: 3200, displayedFrames: 3198, droppedFrames: 2,
            playedAudioBuffers: 4000, lostAudioBuffers: 0, audioRoute: "HDMI (6ch)",
            bitrateMbps: 7.5, positionSeconds: 139, stalls: 0
        )
        store.recordPlayback(pb, memoryMB: 512, force: true)
        store.flushIO()
        try "139.0 [vlc] stats: decoded=3200 displayed=3198; mem 512 MB\n".write(to: prevTrace, atomically: true, encoding: .utf8)
        try "Signal: SIGSEGV (11)\nBacktrace:\n0 libvlc 0x1234\n".write(to: signalLog, atomically: true, encoding: .utf8)

        // Launch 2 (post-crash): detects signal + playback + trace and archives durably.
        store.beginSession(previousTraceURL: prevTrace, crashSignalURL: signalLog)
        #expect(store.hasPendingCrash)
        let snap1 = store.snapshotForUpload(previousTraceURL: prevTrace)
        #expect(snap1.previousSessionCrashed == true)
        #expect(snap1.previousMemoryMB == 512)
        #expect(snap1.previousPlayback?.engine == "VLCKit")
        #expect(snap1.previousPlayback?.positionSeconds == 139)
        #expect(snap1.previousCrashDetail?.contains("SIGSEGV") == true)
        #expect(snap1.previousTraceLines.contains { $0.contains("mem 512 MB") })

        // Launch 3 (even after another unclean exit with no signal/playback):
        // must NOT overwrite the richer crash snapshot with a bare "wasActive" note.
        try "0.5 [app] launch only\n".write(to: prevTrace, atomically: true, encoding: .utf8)
        store.beginSession(previousTraceURL: prevTrace, crashSignalURL: signalLog)
        let snap2 = store.snapshotForUpload(previousTraceURL: prevTrace)
        #expect(snap2.previousSessionCrashed == true)
        #expect(snap2.previousCrashDetail?.contains("SIGSEGV") == true)
        #expect(snap2.previousPlayback?.positionSeconds == 139)

        // Launch 4 after clean background exit: pending crash STILL survives until user submits.
        store.markCleanBackground()
        store.beginSession(previousTraceURL: prevTrace, crashSignalURL: signalLog)
        #expect(store.hasPendingCrash)

        // After user submits diagnostics, clearing pending crash resets state.
        store.clearPendingCrash()
        #expect(!store.hasPendingCrash)
        store.markCleanBackground()
        store.beginSession(previousTraceURL: prevTrace, crashSignalURL: signalLog)
        let snapClean = store.snapshotForUpload(previousTraceURL: prevTrace)
        #expect(snapClean.previousSessionCrashed == false)
        #expect(snapClean.previousCrashDetail == nil)
        #expect(!snapClean.previousTraceLines.isEmpty)
    }

    @Test func encodeWithBudgetTrimsOversizedPayloadsBelowWorkerLimit() throws {
        let hugeLines = (0..<600).map { "line \($0) " + String(repeating: "x", count: 400) }
        let hugeDetail = String(repeating: "frame ", count: 4000)
        let report = DiagnosticsReport(
            platform: "tvOS",
            themeId: "bumper",
            connectionMode: "remote",
            savedAddressCount: 2,
            previousSessionCrashed: true,
            previousCrashDetail: hugeDetail,
            previousTraceLines: hugeLines,
            traceLines: hugeLines
        )
        let encoded = try DiagnosticsUploader.encodeWithBudget(report, maxBytes: 40_000)
        #expect(encoded.count <= 40_000)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(DiagnosticsReport.self, from: encoded)
        #expect(decoded.previousSessionCrashed == true)
        #expect((decoded.previousTraceLines?.count ?? 0) > 0)
        #expect(!decoded.traceLines.isEmpty)
    }

    @Test func contentCacheCapsMemoryAndPurgeMemoryPreservesDisk() async {
        let cache = ContentCache(name: "content-mem-test-\(UUID().uuidString)", memoryLimitBytes: 1024)
        defer { Task { await cache.removeAll() } }

        let payload = String(repeating: "a", count: 400)
        await cache.store(payload, for: "k1")
        await cache.store(payload, for: "k2")
        await cache.store(payload, for: "k3")
        #expect(cache.currentMemoryBytes <= 1024)

        cache.purgeMemory()
        #expect(cache.currentMemoryBytes == 0)
        // Disk copy still survives memory purge.
        let reloaded = await cache.value(String.self, for: "k3")
        #expect(reloaded == payload)
    }
}

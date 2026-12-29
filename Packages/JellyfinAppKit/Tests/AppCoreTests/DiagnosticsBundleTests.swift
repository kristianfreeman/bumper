import Foundation
@testable import AppCore
import Testing

@Suite("Diagnostics bundle")
struct DiagnosticsBundleTests {
    @Test func sanitizeScrubsURLsIPsTokensAndEmails() {
        let raw = #"connect https://home.kristian.io:8096/Items?api_key=abc123secret from 192.168.1.50:8096 Token="deadbeefcafebabe" user@example.com"#
        let clean = DiagnosticsReport.sanitize(raw)
        #expect(!clean.contains("kristian.io"))
        #expect(!clean.contains("abc123secret"))
        #expect(!clean.contains("192.168.1.50"))
        #expect(!clean.contains("deadbeefcafebabe"))
        #expect(!clean.contains("user@example.com"))
        #expect(clean.contains("<url>"))
        #expect(clean.contains("<ip>"))
        #expect(clean.contains("<email>"))
    }

    @Test func reportRoundTripsJSONCleanly() throws {
        let report = DiagnosticsReport(
            platform: "tvOS",
            themeId: "bumper",
            connectionMode: "remote",
            savedAddressCount: 2,
            playback: .init(
                engine: "VLCKit", method: "Direct Play", video: "HEVC 4K", audio: "EAC3 5.1",
                decodedFrames: 120, displayedFrames: 0, droppedFrames: 0, bitrateMbps: 14.2, stalls: 0,
                errorMessage: "Black screen watchdog triggered"
            ),
            traceLines: ["1.000 [vlc] opened https://secret.example.com/Videos/1/stream?api_key=topsecret"]
        )
        #expect(report.traceLines[0].contains("<url>"))
        #expect(!report.traceLines[0].contains("topsecret"))

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(report)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(DiagnosticsReport.self, from: data)
        #expect(decoded.playback?.displayedFrames == 0)
        #expect(decoded.connectionMode == "remote")
    }
}

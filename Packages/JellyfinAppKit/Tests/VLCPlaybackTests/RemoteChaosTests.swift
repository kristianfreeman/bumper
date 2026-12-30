import AppCore
#if os(macOS)
import AppKit
#endif
import Foundation
import JellyfinAPI
import Network
import PlaybackCore
import Synchronization
import Testing
@testable import VLCPlayback

/// Adversarial WAN & lifecycle chaos suite: deterministically simulates stalled
/// headers, paused backpressure past header timeouts, mid-stream TCP RST/EOF,
/// Range-ignoring proxies, listener death (background suspension), immediate
/// stream teardown on stop, and real `VLCEngine` open/cancel/stop churn.
@Suite("Remote playback chaos", .serialized)
struct RemoteChaosTests {
    enum Fault: Sendable {
        /// Accept TCP connection, read request, never send HTTP headers.
        case stallHeaders
        /// Ignore `Range` header and respond with `200 OK` full body.
        case ignoreRange
        /// Send headers + `afterBytes` of body, then abruptly close TCP socket.
        case dropMidStream(afterBytes: Int)
        /// Stream `totalBytes` cleanly with normal Range support.
        case normal
    }

    final class ChaosMediaServer: @unchecked Sendable {
        let queue = DispatchQueue(label: "test.chaos.server")
        let payload: Data
        let listener: NWListener
        private(set) var port: UInt16 = 0
        private let state = Mutex<(fault: Fault, activeConnections: Int, closedConnections: Int, requestCount: Int)>((.normal, 0, 0, 0))

        var fault: Fault {
            get { state.withLock { $0.fault } }
            set { state.withLock { $0.fault = newValue } }
        }
        var activeConnections: Int { state.withLock { $0.activeConnections } }
        var closedConnections: Int { state.withLock { $0.closedConnections } }
        var requestCount: Int { state.withLock { $0.requestCount } }

        init(payload: Data, fault: Fault = .normal) throws {
            self.payload = payload
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            let l = try NWListener(using: params)
            self.listener = l
            self.state.withLock { $0.fault = fault }
            let ready = DispatchSemaphore(value: 0)
            let signaled = Mutex(false)
            l.stateUpdateHandler = { st in
                if st == .ready || { if case .failed = st { return true }; return false }() {
                    let first = signaled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if first { ready.signal() }
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                guard let self else { conn.cancel(); return }
                self.state.withLock { $0.activeConnections += 1 }
                conn.start(queue: self.queue)
                self.read(on: conn, buf: Data())
            }
            l.start(queue: queue)
            guard ready.wait(timeout: .now() + 3) == .success, l.state == .ready, let p = l.port?.rawValue else {
                l.cancel()
                throw URLError(.cannotConnectToHost)
            }
            self.port = p
        }

        func url(path: String) -> URL {
            URL(string: "http://127.0.0.1:\(port)\(path)")!
        }

        func stop() { listener.cancel() }

        private final class CloseFlag: Sendable {
            private let flag = Mutex(false)
            var isClosed: Bool { flag.withLock { $0 } }
            func markIfFirst() -> Bool {
                flag.withLock { closed in
                    guard !closed else { return false }
                    closed = true
                    return true
                }
            }
        }

        private func markClosed(_ conn: NWConnection, tracked: CloseFlag) {
            if tracked.markIfFirst() {
                state.withLock {
                    $0.activeConnections = max(0, $0.activeConnections - 1)
                    $0.closedConnections += 1
                }
            }
            conn.cancel()
        }

        private func read(on conn: NWConnection, buf: Data) {
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
                    .map { String($0.dropFirst("range:".count)).trimmingCharacters(in: .whitespaces) }
                let mode = state.withLock { s -> Fault in
                    s.requestCount += 1
                    return s.fault
                }
                let tracked = CloseFlag()
                // Watch for peer disconnect on every mode.
                @Sendable func watchClose() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] _, _, done, err in
                        guard let self else { return }
                        if done || err != nil {
                            self.markClosed(conn, tracked: tracked)
                        } else {
                            watchClose()
                        }
                    }
                }
                watchClose()
                switch mode {
                case .stallHeaders:
                    return
                case .ignoreRange:
                    sendResponse(on: conn, status: "200 OK", contentRange: nil, slice: payload, dropAfter: nil, tracked: tracked)
                case .dropMidStream(let afterBytes):
                    sendResponse(on: conn, status: "200 OK", contentRange: nil, slice: payload, dropAfter: afterBytes, tracked: tracked)
                case .normal:
                    let total = payload.count
                    var start = 0
                    var endIdx = total - 1
                    var status = "200 OK"
                    var contentRange: String?
                    if let range, range.hasPrefix("bytes=") {
                        let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                        if let s = bounds.first.flatMap({ Int($0) }) {
                            start = min(s, max(0, total - 1))
                            if bounds.count > 1, let e = Int(bounds[1]) { endIdx = min(e, total - 1) }
                            status = "206 Partial Content"
                            contentRange = "bytes \(start)-\(endIdx)/\(total)"
                        }
                    }
                    let slice = payload.subdata(in: start..<(endIdx + 1))
                    sendResponse(on: conn, status: status, contentRange: contentRange, slice: slice, dropAfter: nil, tracked: tracked)
                }
                return
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, err in
                guard let self else { conn.cancel(); return }
                if let data, !data.isEmpty { self.read(on: conn, buf: buf + data) }
                else if done || err != nil {
                    self.state.withLock { $0.activeConnections = max(0, $0.activeConnections - 1); $0.closedConnections += 1 }
                    conn.cancel()
                }
            }
        }

        private func sendResponse(on conn: NWConnection, status: String, contentRange: String?, slice: Data, dropAfter: Int?, tracked: CloseFlag) {
            var head = "HTTP/1.1 \(status)\r\nContent-Type: video/x-matroska\r\nAccept-Ranges: bytes\r\nContent-Length: \(slice.count)\r\n"
            if let contentRange { head += "Content-Range: \(contentRange)\r\n" }
            head += "Connection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .idempotent)
            if let dropAfter {
                let partial = slice.prefix(dropAfter)
                conn.send(content: partial, completion: .contentProcessed { [weak self] _ in
                    self?.markClosed(conn, tracked: tracked)
                })
                return
            }
            // Stream in 32 KiB chunks so backpressure and mid-stream cancels are observable.
            let chunkSize = 32_768
            @Sendable func sendNext(from cursor: Int) {
                if tracked.isClosed { return }
                if cursor >= slice.count {
                    conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                        self?.markClosed(conn, tracked: tracked)
                    })
                    return
                }
                let nextEnd = min(cursor + chunkSize, slice.count)
                let chunk = slice.subdata(in: cursor..<nextEnd)
                conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if error != nil {
                        self.markClosed(conn, tracked: tracked)
                        return
                    }
                    self.queue.async { sendNext(from: nextEnd) }
                })
            }
            sendNext(from: 0)
        }
    }

    @Test func stalledUpstreamHeadersFailFastWith502() async throws {
        let server = try ChaosMediaServer(payload: Data(repeating: 0x11, count: 4096), fault: .stallHeaders)
        defer { server.stop() }

        let proxy = SeekHeadProxy(headerTimeout: 0.4, requestTimeout: 10, highWater: 64 * 1024, lowWater: 16 * 1024)
        let proxied = await proxy.served(server.url(path: "/stall-\(UUID().uuidString).mkv"), isMatroska: false, forceProxy: true)

        let started = ContinuousClock.now
        let (_, response) = try await URLSession.shared.data(from: proxied)
        let elapsed = started.duration(to: .now)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 502)
        #expect(elapsed < .seconds(2), "stalled headers must fail at headerTimeout (0.4 s), not hang: took \(elapsed)")
    }

    @Test func pausedBackpressuredStreamSurvivesPastHeaderTimeout() async throws {
        // 2 MiB payload with small highWater (64 KiB) forces `dataTask.suspend()`
        // while the consumer pauses for 0.8 s (> headerTimeout 0.35 s).
        let payload = Data((0..<(2 << 20)).map { UInt8(($0 * 13) & 0xFF) })
        let server = try ChaosMediaServer(payload: payload, fault: .normal)
        defer { server.stop() }

        let proxy = SeekHeadProxy(headerTimeout: 0.35, requestTimeout: 10, highWater: 64 * 1024, lowWater: 16 * 1024)
        let proxied = await proxy.served(server.url(path: "/pause-\(UUID().uuidString).mp4"), isMatroska: false, forceProxy: true)

        let (bytes, response) = try await URLSession.shared.bytes(for: URLRequest(url: proxied))
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)

        var received = Data()
        received.reserveCapacity(payload.count)
        var pausedOnce = false
        for try await byte in bytes {
            received.append(byte)
            if !pausedOnce, received.count == 128 * 1024 {
                pausedOnce = true
                // Pause longer than headerTimeout while proxy hits highWater & suspends.
                try await Task.sleep(for: .milliseconds(800))
            }
        }
        #expect(received.count == payload.count)
        #expect(received == payload)
    }

    @Test func cancelStreamsImmediatelyUnblocksClientAndCancelsUpstream() async throws {
        let server = try ChaosMediaServer(payload: Data(repeating: 0x33, count: 1024), fault: .stallHeaders)
        defer { server.stop() }

        let proxy = SeekHeadProxy(headerTimeout: 15, requestTimeout: 30, highWater: 64 * 1024, lowWater: 16 * 1024)
        let proxied = await proxy.served(server.url(path: "/cancel-\(UUID().uuidString).mkv"), isMatroska: false, forceProxy: true)

        let fetch = Task {
            try await URLSession.shared.data(from: proxied)
        }
        // Wait until the upstream server actually accepted the stalled request.
        let acceptDeadline = ContinuousClock.now + .seconds(2)
        while server.requestCount == 0 && ContinuousClock.now < acceptDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.requestCount == 1)

        let t0 = ContinuousClock.now
        proxy.cancelStreams(for: proxied)

        // Client fetch must fail or receive 404 immediately instead of waiting
        // 15 s for headerTimeout (even if URLSession retries on EOF).
        do {
            let (_, resp) = try await fetch.value
            let status = (resp as? HTTPURLResponse)?.statusCode
            #expect(status == 404, "if URLSession retried after cancel, unregistered path must immediately return 404, got \(String(describing: status))")
        } catch {}
        #expect(t0.duration(to: .now) < .seconds(2))

        // Upstream connection must also be torn down promptly.
        let closeDeadline = ContinuousClock.now + .seconds(2)
        while server.closedConnections == 0 && ContinuousClock.now < closeDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(server.closedConnections > 0)
    }

    @Test func listenerDeathRecoversOnSamePortForExistingServedURL() async throws {
        let payload = Data((0..<16_384).map { UInt8($0 & 0xFF) })
        let server = try ChaosMediaServer(payload: payload, fault: .normal)
        defer { server.stop() }

        let proxy = SeekHeadProxy(headerTimeout: 2, requestTimeout: 10)
        let proxied = await proxy.served(server.url(path: "/rebind-\(UUID().uuidString).mp4"), isMatroska: false, forceProxy: true)
        let originalPort = await proxy.currentPort()
        #expect(originalPort != 0)

        // First fetch succeeds.
        let (first, _) = try await URLSession.shared.data(from: proxied)
        #expect(first == payload)

        // Simulate iOS/tvOS background suspend killing NWListener.
        await proxy.simulateListenerFailureForTesting()
        await proxy.ensureListening()
        let recoveredPort = await proxy.currentPort()
        #expect(recoveredPort == originalPort, "rebind should keep the same port so existing servedURL stays valid")

        // Existing `proxied` URL must still serve Range requests after recovery.
        var req = URLRequest(url: proxied)
        req.setValue("bytes=100-199", forHTTPHeaderField: "Range")
        let (slice, resp) = try await URLSession.shared.data(for: req)
        let http = try #require(resp as? HTTPURLResponse)
        #expect(http.statusCode == 206)
        #expect(slice == payload.subdata(in: 100..<200))
    }

    @Test func rangeIgnoredAndMidStreamDropDoNotHangOrCrash() async throws {
        let payload = Data((0..<65_536).map { UInt8(($0 * 3) & 0xFF) })
        let server = try ChaosMediaServer(payload: payload, fault: .ignoreRange)
        defer { server.stop() }

        let proxy = SeekHeadProxy(headerTimeout: 2, requestTimeout: 10)
        let proxied = await proxy.served(server.url(path: "/quirky-\(UUID().uuidString).mp4"), isMatroska: false, forceProxy: true)

        var rangeReq = URLRequest(url: proxied)
        rangeReq.setValue("bytes=1024-2047", forHTTPHeaderField: "Range")
        let (fullBody, resp) = try await URLSession.shared.data(for: rangeReq)
        let http = try #require(resp as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(fullBody == payload)

        // Now drop mid-stream after 4096 bytes.
        server.fault = .dropMidStream(afterBytes: 4096)
        let t0 = ContinuousClock.now
        let dropOutcome: Int
        do {
            let (partial, _) = try await URLSession.shared.data(from: proxied)
            dropOutcome = partial.count
        } catch {
            dropOutcome = -1
        }
        #expect(t0.duration(to: .now) < .seconds(2))
        #expect(dropOutcome == -1 || dropOutcome < payload.count)
    }

    /// Real `VLCEngine` + `SeekHeadProxy` chaos on macOS: rapid cancel-mid-load
    /// churn against a stalled remote server, plus real MKV play/pause/seek/stop
    /// when `TestMedia/h264-dts-ass.mkv` is present on disk.
    @MainActor
    @Test func realVLCEngineHandlesStalledRemoteCancelChurnAndPlayStop() async throws {
        Silence.on = true
        let stalled = try ChaosMediaServer(payload: Data(repeating: 0, count: 4096), fault: .stallHeaders)
        defer { stalled.stop() }

        let item = BaseItem(id: "chaos-mkv", name: "Chaos MKV", kind: .movie)
        let source = MediaSource(
            id: "src-chaos",
            container: "mkv",
            mediaStreams: [
                MediaStream(index: 0, type: .video, codec: "h264"),
                MediaStream(index: 1, type: .audio, codec: "dts"),
            ]
        )

        // 1. Rapid open → cancel-mid-load churn against a stalled remote server.
        // Verifies `stop()` immediately unblocks load with `CancellationError`,
        // skips remote `VLCMediaThumbnailer`, and never traps on continuations.
        for i in 0..<4 {
            let engine = VLCEngine(subtitleStyle: VLCSubtitleStyle(.classic, scale: 1, font: .system))
            let plan = PlaybackPlan(
                item: item,
                mediaSource: source,
                url: stalled.url(path: "/churn-\(i).mkv"),
                engine: .vlc,
                method: .directPlay,
                playSessionId: "s-\(i)",
                startPosition: .zero,
                audioStreamIndex: 1,
                subtitleStreamIndex: nil,
                reasons: ["chaos"]
            )
            let loadTask = Task { @MainActor in
                try await engine.load(plan, autoplay: true)
            }
            try await Task.sleep(for: .milliseconds(120))
            // Remote thumbnail must be skipped (never spawn parallel VLCMediaThumbnailer over WAN).
            #expect(await engine.thumbnail(at: .seconds(1)) == nil)
            let t0 = ContinuousClock.now
            engine.stop()
            do {
                try await loadTask.value
                Issue.record("expected cancelled load to throw CancellationError")
            } catch is CancellationError {} catch {}
            #expect(t0.duration(to: .now) < .seconds(2), "stop() must not block main")
            #expect(engine.status == .idle)
        }

        // 2. Real MKV playback through SeekHeadProxy if TestMedia clip exists.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VLCPlaybackTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // JellyfinAppKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let clipURL = repoRoot.appending(path: "TestMedia/h264-dts-ass.mkv")
        guard let clipData = try? Data(contentsOf: clipURL) else { return }

        let mediaServer = try ChaosMediaServer(payload: clipData, fault: .normal)
        defer { mediaServer.stop() }

        let engine = VLCEngine(subtitleStyle: VLCSubtitleStyle(.classic, scale: 1, font: .system))
        #if os(macOS)
        // VLCKit's macOS OpenGL vout requires a backing NSWindow framebuffer.
        let hostWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = engine.videoView
        defer { hostWindow.close() }
        #endif
        let plan = PlaybackPlan(
            item: item,
            mediaSource: source,
            url: mediaServer.url(path: "/real-clip.mkv"),
            engine: .vlc,
            method: .directPlay,
            playSessionId: "s-real",
            startPosition: .zero,
            audioStreamIndex: 1,
            subtitleStreamIndex: nil,
            reasons: ["real-mkv"]
        )
        try await engine.load(plan, autoplay: true)
        #expect(engine.status == .playing)
        // Rendered-frame oracle: verify VLC actually decodes video frames (not a silent black screen).
        let decodeDeadline = ContinuousClock.now + .seconds(3)
        while engine.stats.decodedFrames == 0 && ContinuousClock.now < decodeDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(engine.stats.decodedFrames > 0, "expected real video frames decoded during playback")

        engine.pause()
        #expect(engine.status == .paused)
        engine.play()
        // Rapid seek burst must settle cleanly and never leak continuations or deadlock.
        await engine.seek(to: .seconds(1))
        await engine.seek(to: .seconds(3))
        await engine.seek(to: .seconds(2))
        let stopStart = ContinuousClock.now
        engine.stop()
        #expect(engine.status == .idle)
        #expect(stopStart.duration(to: .now) < .milliseconds(500), "stop() must tear down promptly without blocking main")
    }

    @Test func blackScreenWatchdogDistinguishesHealthyDecodeRefusalAndBlackSurface() {
        // 1. Hardware decode refusal (0 frames decoded for 6s with data arriving) → retryInSoftware.
        var hwRefusal = BlackScreenWatchdog()
        var action: BlackScreenWatchdog.Action = .none
        for sec in 1...6 {
            action = hwRefusal.tick(
                status: .playing, hasVideo: true, currentTime: .seconds(sec),
                decodedFrames: 0, displayedFrames: 0, bitrateMbps: 8.5,
                isSeeking: false, softwareDecode: false, allowsRemoteFallback: true
            )
            if sec < 6 { #expect(action == .none) }
        }
        #expect(action == .retryInSoftware)

        // 2. Software decode still displaying 0 frames while time advances → fallbackToTranscode once.
        var blackSurface = BlackScreenWatchdog()
        for sec in 3...8 {
            action = blackSurface.tick(
                status: .playing, hasVideo: true, currentTime: .seconds(sec),
                decodedFrames: sec * 24, displayedFrames: 0, bitrateMbps: 8.5,
                isSeeking: false, softwareDecode: true, allowsRemoteFallback: true
            )
            if sec < 8 { #expect(action == .none) }
        }
        #expect(action == .fallbackToTranscode)
        // Must not fire fallback twice in a row.
        for sec in 9...16 {
            let repeatAction = blackSurface.tick(
                status: .playing, hasVideo: true, currentTime: .seconds(sec),
                decodedFrames: sec * 24, displayedFrames: 0, bitrateMbps: 8.5,
                isSeeking: false, softwareDecode: true, allowsRemoteFallback: true
            )
            #expect(repeatAction == .none)
        }

        // 3. Healthy playback with displayedFrames > 0 never triggers watchdog.
        var healthy = BlackScreenWatchdog()
        for sec in 1...12 {
            let res = healthy.tick(
                status: .playing, hasVideo: true, currentTime: .seconds(sec),
                decodedFrames: sec * 24, displayedFrames: sec * 24, bitrateMbps: 12.0,
                isSeeking: false, softwareDecode: false, allowsRemoteFallback: true
            )
            #expect(res == .none)
        }

        // 4. Seeking resets the stall counter.
        var seeking = BlackScreenWatchdog()
        for sec in 3...7 {
            _ = seeking.tick(
                status: .playing, hasVideo: true, currentTime: .seconds(sec),
                decodedFrames: 100, displayedFrames: 0, bitrateMbps: 5.0,
                isSeeking: false, softwareDecode: true, allowsRemoteFallback: true
            )
        }
        #expect(seeking.tick(
            status: .playing, hasVideo: true, currentTime: .seconds(8),
            decodedFrames: 100, displayedFrames: 0, bitrateMbps: 5.0,
            isSeeking: true, softwareDecode: true, allowsRemoteFallback: true
        ) == .none)
    }

    @Test func audioGlitchWatchdogCatchesBufferDropsAndSilentAudioOnce() {
        // 1. Sustained audio buffer drops (>= 8 in 5 s) -> fallbackToTranscode once.
        var dropDog = AudioGlitchWatchdog()
        var action: AudioGlitchWatchdog.Action = .none
        for sec in 1...6 {
            action = dropDog.tick(
                status: .playing, hasAudio: true, isMuted: false,
                currentTime: .seconds(sec), playedAudioBuffers: sec * 20,
                lostAudioBuffers: sec * 3, decodedFrames: sec * 24, bitrateMbps: 18.0,
                isSeeking: false, allowsRemoteFallback: true
            )
            if action == .fallbackToTranscode { break }
        }
        #expect(action == .fallbackToTranscode)
        // Must not fire repeatedly after already triggering once.
        #expect(dropDog.tick(
            status: .playing, hasAudio: true, isMuted: false,
            currentTime: .seconds(10), playedAudioBuffers: 200,
            lostAudioBuffers: 50, decodedFrames: 240, bitrateMbps: 18.0,
            isSeeking: false, allowsRemoteFallback: true
        ) == .none)

        // 2. Complete silence (0 played audio buffers for 6 s after initial 3 s settle) -> fallbackToTranscode.
        // Also verifies a resumed movie at 20:00 does NOT false-trigger during the initial buffer fill.
        var silentDog = AudioGlitchWatchdog()
        var silentAction: AudioGlitchWatchdog.Action = .none
        for sec in 1...9 {
            silentAction = silentDog.tick(
                status: .playing, hasAudio: true, isMuted: false,
                currentTime: .seconds(1200 + sec), playedAudioBuffers: 0,
                lostAudioBuffers: 0, decodedFrames: sec * 24, bitrateMbps: 12.0,
                isSeeking: false, allowsRemoteFallback: true
            )
            if sec < 9 { #expect(silentAction == .none) }
        }
        #expect(silentAction == .fallbackToTranscode)

        // 3. Healthy audio (0 lost, played > 0) or muted playback never triggers.
        var healthy = AudioGlitchWatchdog()
        for sec in 1...12 {
            #expect(healthy.tick(
                status: .playing, hasAudio: true, isMuted: false,
                currentTime: .seconds(sec), playedAudioBuffers: sec * 40,
                lostAudioBuffers: 0, decodedFrames: sec * 24, bitrateMbps: 24.0,
                isSeeking: false, allowsRemoteFallback: true
            ) == .none)
        }
        var muted = AudioGlitchWatchdog()
        for sec in 4...12 {
            #expect(muted.tick(
                status: .playing, hasAudio: true, isMuted: true,
                currentTime: .seconds(sec), playedAudioBuffers: 0,
                lostAudioBuffers: 20, decodedFrames: sec * 24, bitrateMbps: 24.0,
                isSeeking: false, allowsRemoteFallback: true
            ) == .none)
        }
    }

    /// Multi-codec 5.1 audio health check over proxied HTTP on real `VLCEngine`:
    /// verifies E-AC-3 5.1, AC-3 5.1, and FLAC 5.1 MKVs decode audio buffers
    /// cleanly with zero audio buffer drops under `:clock-master=audio`.
    @MainActor
    @Test func realVLCEngineDecodesMultichannelAudioWithoutDrops() async throws {
        Silence.on = true
        let corpus = URL(filePath: "/tmp/bumper-chaos-media")
        let fixtures: [(file: String, video: String, audio: String)] = [
            ("hevc-eac3-51.mkv", "hevc", "eac3"),
            ("h264-ac3-51.mkv", "h264", "ac3"),
            ("hevc-flac-51.mkv", "hevc", "flac"),
        ]
        var checked = 0
        for fixture in fixtures {
            let fileURL = corpus.appending(path: fixture.file)
            guard let clipData = try? Data(contentsOf: fileURL) else { continue }
            checked += 1
            let mediaServer = try ChaosMediaServer(payload: clipData, fault: .normal)
            defer { mediaServer.stop() }

            let engine = VLCEngine(subtitleStyle: VLCSubtitleStyle(.classic, scale: 1, font: .system))
            #if os(macOS)
            let hostWindow = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 320, height: 180),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            hostWindow.isReleasedWhenClosed = false
            hostWindow.contentView = engine.videoView
            defer { hostWindow.close() }
            #endif
            let item = BaseItem(id: "audio-\(fixture.audio)", name: fixture.file, kind: .movie)
            let source = MediaSource(
                id: "src-\(fixture.audio)",
                container: "mkv",
                mediaStreams: [
                    MediaStream(index: 0, type: .video, codec: fixture.video),
                    MediaStream(index: 1, type: .audio, codec: fixture.audio),
                ]
            )
            let plan = PlaybackPlan(
                item: item, mediaSource: source,
                url: mediaServer.url(path: "/\(fixture.file)"),
                engine: .vlc, method: .directPlay, playSessionId: "s-\(fixture.audio)",
                startPosition: .zero, audioStreamIndex: 1, subtitleStreamIndex: nil,
                reasons: ["audio-chaos"]
            )
            try await engine.load(plan, autoplay: true)
            let deadline = ContinuousClock.now + .seconds(3)
            while (engine.stats.decodedAudioBuffers == 0 || engine.stats.decodedFrames == 0) && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            #expect(engine.stats.decodedAudioBuffers > 0, "\(fixture.file): expected audio decoded")
            #expect(engine.stats.lostAudioBuffers == 0, "\(fixture.file): lost \(engine.stats.lostAudioBuffers) audio buffers")
            engine.stop()
        }
        // Only assert if ffmpeg generated the synthetic corpus on this machine.
        if FileManager.default.fileExists(atPath: corpus.appending(path: "hevc-eac3-51.mkv").path) {
            #expect(checked == fixtures.count)
        }
    }
}

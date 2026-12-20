import Foundation
import Network
import PlaybackCore
import Synchronization
import Testing
@testable import VLCPlayback

@Suite("Stream proxy")
struct SeekHeadProxyTests {
    /// Dark City's first 118 bytes (mkvmerge 7.1): SeekHead lists Cues before Tracks.
    static let darkCityHead = Data(hex: "1a45dfa3a34286810142f7810142f2810442f381084282886d6174726f736b6142878104428581021853806701000004cc87f1e3114d9b74bd4dbb8f53ab841c53bb6b53ac8504cc82cf4b4dbb8c53ab841043a77053ac8218a24dbb8b53ab841549a96653ac81424dbb8b53ab841654ae6b53ac81e3")

    static func sampleMKV(size: Int = 16_384) -> Data {
        var data = darkCityHead
        let rest = max(0, size - data.count)
        data.append(contentsOf: (0..<rest).map { UInt8($0 & 0xFF) })
        return data
    }

    static func expectedPatched(_ raw: Data) -> Data {
        var patched = raw
        if let fix = MatroskaSeekHead.fix(head: Data(raw.prefix(MatroskaSeekHead.headLength))) {
            MatroskaSeekHead.apply(fix, to: &patched, at: 0)
        }
        return patched
    }

    /// Minimal HTTP/1.1 Range-capable server on 127.0.0.1 for testing `SeekHeadProxy`.
    final class StubServer: @unchecked Sendable {
        let queue = DispatchQueue(label: "test.stub.server")
        let payload: Data
        let listener: NWListener
        private(set) var port: UInt16 = 0

        struct RecordedRequest: Sendable {
            var method: String
            var range: String?
            var acceptEncoding: String?
        }

        private let state = Mutex<(requests: [RecordedRequest], cancelledSlowStreams: Int)>(([], 0))
        var requests: [RecordedRequest] { state.withLock { $0.requests } }
        var cancelledSlowStreams: Int { state.withLock { $0.cancelledSlowStreams } }

        init(payload: Data) throws {
            self.payload = payload
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            let l = try NWListener(using: params)
            self.listener = l
            self.port = 0
            let ready = DispatchSemaphore(value: 0)
            let signaled = Mutex(false)
            l.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed:
                    let first = signaled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if first { ready.signal() }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                guard let self else { conn.cancel(); return }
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

        private func read(on conn: NWConnection, buf: Data) {
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let parts = lines.first?.split(separator: " ") ?? []
                let method = parts.first.map(String.init) ?? "GET"
                let path = parts.count > 1 ? String(parts[1]) : "/"
                var range: String?
                var acceptEncoding: String?
                for line in lines.dropFirst() {
                    let lower = line.lowercased()
                    if lower.hasPrefix("range:") {
                        range = String(line.dropFirst("range:".count)).trimmingCharacters(in: .whitespaces)
                    } else if lower.hasPrefix("accept-encoding:") {
                        acceptEncoding = String(line.dropFirst("accept-encoding:".count)).trimmingCharacters(in: .whitespaces)
                    }
                }
                state.withLock { $0.requests.append(RecordedRequest(method: method, range: range, acceptEncoding: acceptEncoding)) }

                if path.contains("slow") {
                    serveSlow(on: conn)
                    return
                }
                servePayload(on: conn, method: method, range: range)
                return
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, err in
                guard let self else { conn.cancel(); return }
                if let data, !data.isEmpty { self.read(on: conn, buf: buf + data) }
                else if done || err != nil { conn.cancel() }
            }
        }

        private func servePayload(on conn: NWConnection, method: String, range: String?) {
            let total = payload.count
            var start = 0
            var end = total - 1
            var status = "200 OK"
            var contentRange: String?
            if let range, range.hasPrefix("bytes=") {
                let spec = range.dropFirst("bytes=".count)
                let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
                if let s = bounds.first.flatMap({ Int($0) }) {
                    start = min(s, total - 1)
                    if bounds.count > 1, let e = Int(bounds[1]) {
                        end = min(e, total - 1)
                    }
                    status = "206 Partial Content"
                    contentRange = "bytes \(start)-\(end)/\(total)"
                }
            }
            let slice = payload.subdata(in: start..<(end + 1))
            var head = "HTTP/1.1 \(status)\r\n"
            head += "Content-Type: video/x-matroska\r\n"
            head += "Accept-Ranges: bytes\r\n"
            head += "Content-Length: \(slice.count)\r\n"
            if let contentRange { head += "Content-Range: \(contentRange)\r\n" }
            head += "Connection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .idempotent)
            if method != "HEAD" {
                conn.send(content: slice, completion: .idempotent)
            }
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }

        private func serveSlow(on conn: NWConnection) {
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 100000000\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .idempotent)
            let chunk = Data(repeating: 0x42, count: 16_384)
            @Sendable func pump() {
                conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if error != nil {
                        self.state.withLock { $0.cancelledSlowStreams += 1 }
                        conn.cancel()
                        return
                    }
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(25)) { pump() }
                })
            }
            // Watch for client close.
            conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] _, _, done, error in
                if done || error != nil {
                    self?.state.withLock { $0.cancelledSlowStreams += 1 }
                    conn.cancel()
                }
            }
            pump()
        }
    }

    @Test func remoteProxyPatchesMKVInlineWithZeroExtraProbeRequest() async throws {
        let raw = Self.sampleMKV()
        let server = try StubServer(payload: raw)
        defer { server.stop() }

        let upstream = server.url(path: "/Videos/inline-\(UUID().uuidString)/stream.mkv")
        let proxied = await SeekHeadProxy.shared.served(upstream, isMatroska: true, forceProxy: true)
        #expect(proxied.host() == "127.0.0.1")
        #expect(server.requests.isEmpty, "remote proxy must not issue a pre-probe Range request before VLC opens")

        let (data, response) = try await URLSession.shared.data(from: proxied)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(server.requests.count == 1)
        #expect(server.requests[0].acceptEncoding == "identity")
        #expect(data == Self.expectedPatched(raw))
        #expect(MatroskaSeekHead.fix(head: Data(data.prefix(MatroskaSeekHead.headLength))) == nil)
    }

    @Test func rangeRequestsPreserveHeadersAndPatchSeekHeadAcrossBoundaries() async throws {
        let raw = Self.sampleMKV()
        let expected = Self.expectedPatched(raw)
        let server = try StubServer(payload: raw)
        defer { server.stop() }

        let upstream = server.url(path: "/Videos/range-\(UUID().uuidString)/stream.mkv")
        let proxied = await SeekHeadProxy.shared.served(upstream, isMatroska: true, forceProxy: true)

        // Opening full-range GET triggers inline SeekHead inspection + caching.
        var r0 = URLRequest(url: proxied)
        r0.setValue("bytes=0-", forHTTPHeaderField: "Range")
        let (full, resp0) = try await URLSession.shared.data(for: r0)
        let http0 = try #require(resp0 as? HTTPURLResponse)
        #expect(http0.statusCode == 206)
        #expect(http0.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(http0.value(forHTTPHeaderField: "Content-Range") == "bytes 0-\(raw.count - 1)/\(raw.count)")
        #expect(full == expected)

        // Slice straddling the SeekHead body boundary (57..<118).
        var r1 = URLRequest(url: proxied)
        r1.setValue("bytes=80-150", forHTTPHeaderField: "Range")
        let (mid, resp1) = try await URLSession.shared.data(for: r1)
        let http1 = try #require(resp1 as? HTTPURLResponse)
        #expect(http1.statusCode == 206)
        #expect(mid == expected.subdata(in: 80..<151))

        // Slice past SeekHead.
        var r2 = URLRequest(url: proxied)
        r2.setValue("bytes=5000-5099", forHTTPHeaderField: "Range")
        let (tail, resp2) = try await URLSession.shared.data(for: r2)
        let http2 = try #require(resp2 as? HTTPURLResponse)
        #expect(http2.statusCode == 206)
        #expect(tail == expected.subdata(in: 5000..<5100))
    }

    @Test func nonMKVRemoteFilesPassThroughUntouchedAndSupportHEAD() async throws {
        let raw = Data((0..<8192).map { UInt8(($0 * 7) & 0xFF) })
        let server = try StubServer(payload: raw)
        defer { server.stop() }

        let upstream = server.url(path: "/Videos/plain-\(UUID().uuidString)/stream.mp4")
        let proxied = await SeekHeadProxy.shared.served(upstream, isMatroska: false, forceProxy: true)

        var headReq = URLRequest(url: proxied)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await URLSession.shared.data(for: headReq)
        let httpHead = try #require(headResp as? HTTPURLResponse)
        #expect(httpHead.statusCode == 200)
        #expect(httpHead.value(forHTTPHeaderField: "Content-Length") == "\(raw.count)")
        #expect(headData.isEmpty)

        let (data, _) = try await URLSession.shared.data(from: proxied)
        #expect(data == raw)
    }

    @Test func clientDisconnectCancelsUpstreamStream() async throws {
        let server = try StubServer(payload: Data(repeating: 1, count: 1024))
        defer { server.stop() }

        let upstream = server.url(path: "/Videos/slow-\(UUID().uuidString)/stream.mkv")
        let proxied = await SeekHeadProxy.shared.served(upstream, isMatroska: false, forceProxy: true)

        let task = Task {
            let (bytes, _) = try await URLSession.shared.bytes(for: URLRequest(url: proxied))
            var count = 0
            for try await _ in bytes {
                count += 1
                if count >= 64 { break }
            }
        }
        try await task.value

        // Give the cancellation signal a short moment to propagate to the stub server.
        let deadline = ContinuousClock.now + .seconds(2)
        while server.cancelledSlowStreams == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(server.cancelledSlowStreams > 0, "dropping the loopback client must cancel the upstream task")
    }
}

private extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            bytes.append(UInt8(hex[i..<next], radix: 16)!)
            i = next
        }
        self.init(bytes)
    }
}

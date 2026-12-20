import Foundation
import Instrumentation
import JellyfinAPI
import Network
import PlaybackCore
import Synchronization

/// Local HTTP proxy (`http://127.0.0.1:<port>/…`) for VLCKit streams.
///
/// Serves two roles:
/// 1. **All remote HTTP(S) direct-play streams** run through Apple's
///    `URLSession` (TLS 1.3, HTTP/2 & HTTP/3, Happy Eyeballs IPv6/IPv4 racing,
///    warm connection reuse across Range seeks) instead of VLCKit's own
///    `securetransport` + POSIX connect + `h2conn` stack, which stalls or
///    fails over reverse proxies and residential WAN links.
/// 2. **MKVs whose SeekHead lists Cues before Tracks** (which VLCKit cannot
///    seek in — see `MatroskaSeekHead`) have those few header bytes reordered
///    on the fly without touching the rest of the file or transcoding. For
///    remote MKVs the first 4 KB are inspected inline on VLC's opening GET so
///    there is zero extra probe round-trip.
final class SeekHeadProxy: @unchecked Sendable {
    static let shared = SeekHeadProxy()

    /// Everything below runs on this queue: the listener, its connections
    /// and URLSession's callbacks.
    private let queue = DispatchQueue(label: "mkv.seekhead.proxy", qos: .userInitiated)
    private var listener: NWListener?
    private var port: UInt16 = 0

    struct RegisteredFile {
        var upstream: URL
        var isMatroska: Bool
        var key: String
        var remote: Bool
    }

    private var files: [String: RegisteredFile] = [:]
    private var fileOrder: [String] = []
    private static let maxRegisteredFiles = 64

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60 * 60 * 12
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        let delegates = OperationQueue()
        delegates.underlyingQueue = queue
        delegates.maxConcurrentOperationCount = 1
        return URLSession(configuration: config, delegate: nil, delegateQueue: delegates)
    }()

    /// Registers `upstream` on the local proxy and returns its `127.0.0.1` URL.
    func register(_ upstream: URL, isMatroska: Bool, remote: Bool) throws -> URL {
        try queue.sync {
            try startIfNeeded()
            let ext = upstream.pathExtension.isEmpty ? (isMatroska ? "mkv" : "bin") : upstream.pathExtension
            let path = "/\(UUID().uuidString).\(ext)"
            files[path] = RegisteredFile(upstream: upstream, isMatroska: isMatroska, key: upstream.path(), remote: remote)
            fileOrder.append(path)
            while fileOrder.count > Self.maxRegisteredFiles {
                let oldest = fileOrder.removeFirst()
                files.removeValue(forKey: oldest)
            }
            return URL(string: "http://127.0.0.1:\(port)\(path)")!
        }
    }

    private func startIfNeeded() throws {
        if let listener, listener.state == .ready { return }
        listener?.cancel()
        listener = nil
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        let signaled = Mutex(false)
        l.stateUpdateHandler = { [weak self, weak l] state in
            switch state {
            case .ready:
                let first = signaled.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if first { ready.signal() }
            case .failed, .cancelled:
                let first = signaled.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if first { ready.signal() }
                self?.queue.async { [weak self, weak l] in
                    guard let self, let l, self.listener === l else { return }
                    self.listener = nil
                }
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.queue.async { [weak self] in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.readRequest(on: connection, buffer: Data())
            }
        }
        // Its own queue to come up on: this one is waiting for it.
        l.start(queue: DispatchQueue(label: "mkv.seekhead.listener"))
        guard ready.wait(timeout: .now() + 3) == .success, l.state == .ready, let p = l.port?.rawValue else {
            l.cancel()
            throw URLError(.cannotConnectToHost)
        }
        listener = l
        port = p
        TraceFile.write("vlc", "stream proxy on 127.0.0.1:\(p)")
    }

    // MARK: Which files

    private lazy var probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config)
    }()

    /// Files already looked at (the server's path, without the query): the
    /// fix, or none. A reopen or a second play doesn't ask again.
    private let checked = Mutex<[String: MatroskaSeekHead.Fix?]>([:])

    func cachedFix(for key: String) -> MatroskaSeekHead.Fix?? {
        checked.withLock { $0[key] }
    }

    func storeFix(_ fix: MatroskaSeekHead.Fix?, for key: String) {
        checked.withLock { $0[key] = .some(fix) }
    }

    /// The URL VLCKit should open for an HTTP(S) stream at `upstream`:
    /// - **Remote streams**: always proxied via `URLSession` (with inline MKV
    ///   SeekHead inspection on the opening GET — zero extra round-trip).
    /// - **Local streams**: proxied only when an MKV's SeekHead lists Cues
    ///   before Tracks; everything else plays straight from the LAN server.
    func served(_ upstream: URL, isMatroska: Bool, forceProxy: Bool = false) async -> URL {
        let remote = !upstream.isOnLocalNetwork
        if remote || forceProxy {
            guard let url = try? register(upstream, isMatroska: isMatroska, remote: true) else { return upstream }
            TraceFile.write("vlc", "remote stream proxied through 127.0.0.1 (URLSession)")
            return url
        }
        guard isMatroska else { return upstream }
        let key = upstream.path()
        let known = cachedFix(for: key)
        let fix: MatroskaSeekHead.Fix?
        if let known { fix = known } else {
            guard let head = await fetchHead(upstream) else { return upstream }
            fix = MatroskaSeekHead.fix(head: head)
            storeFix(fix, for: key)
        }
        guard fix != nil, let url = try? register(upstream, isMatroska: true, remote: false) else { return upstream }
        TraceFile.write("vlc", "MKV lists its index before its tracks (VLCKit couldn't seek): served with them in order, through 127.0.0.1")
        return url
    }

    /// Reads at most `MatroskaSeekHead.headLength` bytes via Range request.
    /// Streams and caps the read so a server/proxy that ignores Range (returning
    /// 200 OK with a multi-GB file) can never hang or OOM the app.
    private func fetchHead(_ upstream: URL) async -> Data? {
        var request = URLRequest(url: upstream, timeoutInterval: 3)
        request.setValue("bytes=0-\(MatroskaSeekHead.headLength - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let (bytes, response) = try? await probeSession.bytes(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 206 || (http.statusCode == 200 && http.expectedContentLength > 0 && http.expectedContentLength <= MatroskaSeekHead.headLength)
        else { return nil }
        var head = Data()
        head.reserveCapacity(MatroskaSeekHead.headLength)
        do {
            for try await byte in bytes {
                head.append(byte)
                if head.count >= MatroskaSeekHead.headLength { break }
            }
        } catch {
            if head.isEmpty { return nil }
        }
        return head.isEmpty ? nil : head
    }

    // MARK: One request per connection

    private func readRequest(on connection: NWConnection, buffer: Data) {
        if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
                .map { String($0.dropFirst("range:".count)).trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 2, let file = files[String(parts[1].split(separator: "?").first ?? "")] else {
                finish(connection, status: "404 Not Found")
                return
            }
            Relay(proxy: self, connection: connection, file: file, method: String(parts[0]), range: range, session: session).start()
            return
        }
        guard buffer.count < 16 * 1024 else { finish(connection, status: "400 Bad Request"); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            if let data, !data.isEmpty { self.readRequest(on: connection, buffer: buffer + data) }
            else if done || error != nil { connection.cancel() }
        }
    }

    private func finish(_ connection: NWConnection, status: String) {
        connection.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    /// One range of the file, from the server to VLCKit, fixed on the way if
    /// needed. Reads up to `highWater` ahead of what VLCKit has taken so WAN
    /// pipes stay saturated while memory stays bounded.
    private final class Relay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        /// Backpressure window: 8 MiB read-ahead for smooth WAN delivery,
        /// resuming at 2 MiB; immediately released on seek/close.
        private static let highWater = 8 << 20
        private static let lowWater = 2 << 20

        let proxy: SeekHeadProxy
        let connection: NWConnection
        let file: RegisteredFile
        let method: String
        let range: String?
        let session: URLSession
        let startedAt = ContinuousClock.now
        var task: URLSessionDataTask?
        var offset = 0                     // the file position of the next byte to VLCKit
        var inFlight = 0
        var held = false
        var answered = false
        var cancelled = false
        var fix: MatroskaSeekHead.Fix?
        var needsInlineHeadCheck = false
        var headBuffer = Data()

        init(proxy: SeekHeadProxy, connection: NWConnection, file: RegisteredFile, method: String, range: String?, session: URLSession) {
            self.proxy = proxy
            self.connection = connection
            self.file = file
            self.method = method
            self.range = range
            self.session = session
        }

        func start() {
            var request = URLRequest(url: file.upstream)
            request.httpMethod = method == "HEAD" ? "HEAD" : "GET"
            // Never let a reverse proxy gzip a media stream (would break Content-Length/Range).
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            let task = session.dataTask(with: request)
            task.delegate = self
            self.task = task
            // VLCKit hung up (a seek opens a new one): stop reading for it.
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled:
                    self?.cancel()
                default: break
                }
            }
            watchClientClose()
            task.resume()
        }

        /// Passive read on the loopback socket so a FIN/RST from VLCKit
        /// immediately cancels the upstream `URLSessionDataTask` even while
        /// `Relay` is suspended at high water or waiting for headers.
        private func watchClientClose() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self] _, _, isComplete, error in
                guard let self, !self.cancelled else { return }
                if isComplete || error != nil {
                    self.cancel()
                } else {
                    self.watchClientClose()
                }
            }
        }

        private func cancel() {
            guard !cancelled else { return }
            cancelled = true
            task?.cancel()
            connection.cancel()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard !cancelled, let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
            answered = true
            var head = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized)\r\n"
            for name in ["Content-Length", "Content-Range", "Content-Type", "Accept-Ranges", "Last-Modified", "ETag"] {
                if let value = http.value(forHTTPHeaderField: name) { head += "\(name): \(value)\r\n" }
            }
            head += "Connection: close\r\n\r\n"
            // "bytes 1234-5678/9999": where this range starts in the file.
            if let r = http.value(forHTTPHeaderField: "Content-Range"),
               let first = r.split(separator: " ").last?.split(separator: "-").first, let start = Int(first) {
                offset = start
            }
            let ms = Int(startedAt.duration(to: .now).milliseconds)
            if !(200..<300).contains(http.statusCode) {
                TraceFile.write("vlc", "stream proxy \(method) \(range ?? "full") → HTTP \(http.statusCode) in \(ms) ms")
            } else if offset == 0 {
                TraceFile.write("vlc", "stream proxy \(method) \(range ?? "full") → HTTP \(http.statusCode) in \(ms) ms")
            }
            if method != "HEAD", (200..<300).contains(http.statusCode), file.isMatroska {
                if let known = proxy.cachedFix(for: file.key) {
                    fix = known
                } else if offset == 0 {
                    needsInlineHeadCheck = true
                    headBuffer.reserveCapacity(MatroskaSeekHead.headLength)
                }
            }
            connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
                if error != nil { self?.cancel() }
            })
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !cancelled else { dataTask.cancel(); return }
            if needsInlineHeadCheck {
                headBuffer.append(data)
                guard headBuffer.count >= MatroskaSeekHead.headLength else { return }
                needsInlineHeadCheck = false
                let computed = MatroskaSeekHead.fix(head: Data(headBuffer.prefix(MatroskaSeekHead.headLength)))
                proxy.storeFix(computed, for: file.key)
                fix = computed
                if computed != nil {
                    TraceFile.write("vlc", "MKV lists its index before its tracks: patched inline through 127.0.0.1")
                }
                var chunk = headBuffer
                headBuffer.removeAll(keepingCapacity: false)
                sendChunk(&chunk, on: dataTask)
                return
            }
            var chunk = data
            sendChunk(&chunk, on: dataTask)
        }

        private func sendChunk(_ chunk: inout Data, on dataTask: URLSessionDataTask) {
            if let fix { MatroskaSeekHead.apply(fix, to: &chunk, at: offset) }
            let count = chunk.count
            offset += count
            inFlight += count
            if inFlight > Self.highWater, !held { held = true; dataTask.suspend() }
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil {
                    self.cancel()
                    return
                }
                self.inFlight -= count
                if self.held, !self.cancelled, self.inFlight < Self.lowWater {
                    self.held = false
                    self.task?.resume()
                }
            })
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            guard !cancelled else { return }
            if needsInlineHeadCheck, !headBuffer.isEmpty {
                needsInlineHeadCheck = false
                var chunk = headBuffer
                headBuffer.removeAll(keepingCapacity: false)
                if let computed = MatroskaSeekHead.fix(head: chunk) {
                    proxy.storeFix(computed, for: file.key)
                    MatroskaSeekHead.apply(computed, to: &chunk, at: offset)
                }
                offset += chunk.count
                connection.send(content: chunk, completion: .idempotent)
            }
            if !answered {
                TraceFile.write("vlc", "stream proxy upstream failed (\(range ?? "full")): \(error?.localizedDescription ?? "no response")")
                connection.send(content: Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .idempotent)
            } else if let error, (error as? URLError)?.code != .cancelled {
                TraceFile.write("vlc", "stream proxy upstream ended early at \(offset): \(error.localizedDescription)")
            }
            // After everything queued before it has gone out.
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
                connection.cancel()
            })
        }
    }
}

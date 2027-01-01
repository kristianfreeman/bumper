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

    /// Everything below runs on this serial queue: the listener, its
    /// connections, active relays and URLSession's delegate callbacks.
    private let queue = DispatchQueue(label: "mkv.seekhead.proxy", qos: .userInitiated)
    private var listener: NWListener?
    private var isStartingListener = false
    private var startWaiters: [(Result<UInt16, any Error>) -> Void] = []
    private var startTimeout: DispatchWorkItem?
    private var port: UInt16 = 0
    /// Preferred port to rebind if iOS/tvOS suspends or cancels the listener
    /// while a `VLCEngine` still holds a `127.0.0.1:<port>` URL.
    private var desiredPort: UInt16 = 0

    let headerTimeout: TimeInterval
    let requestTimeout: TimeInterval
    let highWater: Int
    let lowWater: Int

    struct RegisteredFile {
        var path: String
        var upstream: URL
        var isMatroska: Bool
        var key: String
        var remote: Bool
    }

    private var files: [String: RegisteredFile] = [:]
    private var fileOrder: [String] = []
    private var activeRelays: [String: [ObjectIdentifier: Relay]] = [:]
    private static let maxRegisteredFiles = 64

    #if os(iOS) || os(tvOS)
    private static let defaultHighWater = 8 << 20
    private static let defaultLowWater = 4 << 20
    #else
    private static let defaultHighWater = 12 << 20
    private static let defaultLowWater = 6 << 20
    #endif

    init(
        headerTimeout: TimeInterval = 20,
        requestTimeout: TimeInterval = 300,
        highWater: Int = SeekHeadProxy.defaultHighWater,
        lowWater: Int = SeekHeadProxy.defaultLowWater
    ) {
        self.headerTimeout = headerTimeout
        self.requestTimeout = requestTimeout
        self.highWater = highWater
        self.lowWater = lowWater
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        // Keep the per-request idle timeout generous so pausing playback or
        // suspending `dataTask` at backpressure `highWater` never kills a live
        // stream after 20 s; initial header stalls are bounded separately by
        // `Relay`'s `headerTimeout` watchdog.
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = 60 * 60 * 12
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        let delegates = OperationQueue()
        delegates.underlyingQueue = queue
        delegates.maxConcurrentOperationCount = 1
        return URLSession(configuration: config, delegate: nil, delegateQueue: delegates)
    }()

    /// Registers `upstream` on the local proxy and returns its `127.0.0.1` URL.
    /// Never blocks the caller's thread or actor.
    func register(_ upstream: URL, isMatroska: Bool, remote: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                ensureListenerOnQueue { [self] result in
                    switch result {
                    case .success(let p):
                        let ext = upstream.pathExtension.isEmpty ? (isMatroska ? "mkv" : "bin") : upstream.pathExtension
                        let path = "/\(UUID().uuidString).\(ext)"
                        files[path] = RegisteredFile(path: path, upstream: upstream, isMatroska: isMatroska, key: upstream.path(), remote: remote)
                        fileOrder.append(path)
                        while fileOrder.count > Self.maxRegisteredFiles {
                            let oldest = fileOrder.removeFirst()
                            files.removeValue(forKey: oldest)
                            cancelRelaysOnQueue(forPath: oldest)
                        }
                        continuation.resume(returning: URL(string: "http://127.0.0.1:\(p)\(path)")!)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Ensures the loopback listener is running (re-binding the previous port
    /// when possible if the OS tore it down while backgrounded).
    func ensureListening() async {
        _ = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, any Error>) in
            queue.async { [self] in
                ensureListenerOnQueue { continuation.resume(with: $0) }
            }
        }
    }

    /// Immediately cancels every open loopback connection and upstream
    /// `URLSessionDataTask` serving `proxiedURL`. Calling this before stopping
    /// `VLCMediaPlayer` unblocks libvlc's input thread in milliseconds instead
    /// of waiting on a stalled remote socket. When `unregister` is true (the
    /// default), the path is also removed so `:http-reconnect` retries during
    /// teardown fail immediately with 404 instead of opening a fresh upstream
    /// connection.
    func cancelStreams(for proxiedURL: URL?, unregister: Bool = true) {
        guard let proxiedURL, proxiedURL.host() == "127.0.0.1" else { return }
        let path = proxiedURL.path()
        queue.async { [self] in
            if unregister {
                files.removeValue(forKey: path)
                fileOrder.removeAll { $0 == path }
            }
            cancelRelaysOnQueue(forPath: path)
        }
    }

    /// Test hook: tears down the active listener as iOS/tvOS background
    /// suspension does, leaving registered files and `desiredPort` intact.
    func simulateListenerFailureForTesting() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                listener?.cancel()
                listener = nil
                isStartingListener = false
                startTimeout?.cancel()
                startTimeout = nil
                continuation.resume()
            }
        }
    }

    /// Current listener port (0 if not started).
    func currentPort() async -> UInt16 {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: port)
            }
        }
    }

    private func cancelRelaysOnQueue(forPath path: String) {
        guard let relays = activeRelays.removeValue(forKey: path) else { return }
        for relay in relays.values {
            relay.cancel()
        }
    }

    private func trackRelay(_ relay: Relay, forPath path: String) {
        activeRelays[path, default: [:]][ObjectIdentifier(relay)] = relay
    }

    private func untrackRelay(_ relay: Relay, forPath path: String) {
        activeRelays[path]?.removeValue(forKey: ObjectIdentifier(relay))
        if activeRelays[path]?.isEmpty == true {
            activeRelays.removeValue(forKey: path)
        }
    }

    private func ensureListenerOnQueue(completion: @escaping (Result<UInt16, any Error>) -> Void) {
        if let listener, listener.state == .ready, port != 0 {
            completion(.success(port))
            return
        }
        startWaiters.append(completion)
        guard !isStartingListener else { return }
        isStartingListener = true
        let preferred = desiredPort != 0 ? NWEndpoint.Port(rawValue: desiredPort) : nil
        startListenerOnQueue(preferredPort: preferred, allowFallbackToEphemeral: preferred != nil)
    }

    private func finishStartWaitersOnQueue(_ result: Result<UInt16, any Error>) {
        isStartingListener = false
        startTimeout?.cancel()
        startTimeout = nil
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter(result) }
    }

    private func startListenerOnQueue(preferredPort: NWEndpoint.Port?, allowFallbackToEphemeral: Bool) {
        listener?.cancel()
        listener = nil
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true

        let l: NWListener
        do {
            l = if let preferredPort { try NWListener(using: params, on: preferredPort) } else { try NWListener(using: params) }
        } catch {
            if allowFallbackToEphemeral {
                startListenerOnQueue(preferredPort: nil, allowFallbackToEphemeral: false)
                return
            }
            finishStartWaitersOnQueue(.failure(error))
            return
        }

        listener = l
        startTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak l] in
            guard let self, let l, self.listener === l, self.isStartingListener else { return }
            l.cancel()
            self.listener = nil
            self.finishStartWaitersOnQueue(.failure(URLError(.cannotConnectToHost)))
        }
        startTimeout = timeout
        queue.asyncAfter(deadline: .now() + 3, execute: timeout)

        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self, let l, self.listener === l else { return }
            switch state {
            case .ready:
                if let p = l.port?.rawValue, p != 0 {
                    self.port = p
                    self.desiredPort = p
                    TraceFile.write("vlc", "stream proxy on 127.0.0.1:\(p)")
                    self.finishStartWaitersOnQueue(.success(p))
                } else {
                    l.cancel()
                    self.listener = nil
                    self.finishStartWaitersOnQueue(.failure(URLError(.cannotConnectToHost)))
                }
            case .failed(let error):
                l.cancel()
                self.listener = nil
                if self.isStartingListener {
                    if allowFallbackToEphemeral {
                        self.startListenerOnQueue(preferredPort: nil, allowFallbackToEphemeral: false)
                    } else {
                        self.finishStartWaitersOnQueue(.failure(error))
                    }
                } else {
                    TraceFile.write("vlc", "stream proxy listener failed: \(error.localizedDescription)")
                }
            case .cancelled:
                self.listener = nil
                if self.isStartingListener {
                    self.finishStartWaitersOnQueue(.failure(URLError(.cancelled)))
                }
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.readRequest(on: connection, buffer: Data())
        }
        l.start(queue: queue)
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
            guard let url = try? await register(upstream, isMatroska: isMatroska, remote: true) else { return upstream }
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
        guard fix != nil, let url = try? await register(upstream, isMatroska: true, remote: false) else { return upstream }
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
    /// needed. Reads up to `proxy.highWater` ahead of what VLCKit has taken so
    /// WAN pipes stay saturated while memory stays bounded.
    private final class Relay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let proxy: SeekHeadProxy
        let connection: NWConnection
        let file: RegisteredFile
        let method: String
        let range: String?
        let session: URLSession
        let startedAt = ContinuousClock.now
        var task: URLSessionDataTask?
        var headerTimer: DispatchWorkItem?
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
            proxy.trackRelay(self, forPath: file.path)
            // Fail fast if upstream never answers with HTTP headers, without
            // imposing a short idle timeout on paused/backpressured streams.
            let timer = DispatchWorkItem { [weak self] in
                guard let self, !self.cancelled, !self.answered else { return }
                self.failBeforeHeaders("upstream response headers timed out after \(Int(self.proxy.headerTimeout)) s")
            }
            headerTimer = timer
            proxy.queue.asyncAfter(deadline: .now() + proxy.headerTimeout, execute: timer)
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

        private func failBeforeHeaders(_ reason: String) {
            guard !cancelled, !answered else { return }
            cancelled = true
            headerTimer?.cancel()
            headerTimer = nil
            proxy.untrackRelay(self, forPath: file.path)
            connection.stateUpdateHandler = nil
            TraceFile.write("vlc", "stream proxy upstream failed (\(range ?? "full")): \(reason)")
            let currentTask = task
            task = nil
            if held {
                held = false
                currentTask?.resume()
            }
            currentTask?.cancel()
            connection.send(
                content: Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { [connection] _ in connection.cancel() }
            )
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

        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            headerTimer?.cancel()
            headerTimer = nil
            proxy.untrackRelay(self, forPath: file.path)
            connection.stateUpdateHandler = nil
            let currentTask = task
            task = nil
            if held {
                held = false
                currentTask?.resume()
            }
            currentTask?.cancel()
            connection.cancel()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard !cancelled, let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
            answered = true
            headerTimer?.cancel()
            headerTimer = nil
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
            if inFlight > proxy.highWater, !held { held = true; dataTask.suspend() }
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil {
                    self.cancel()
                    return
                }
                self.inFlight -= count
                if self.held, !self.cancelled, self.inFlight < self.proxy.lowWater {
                    self.held = false
                    self.task?.resume()
                }
            })
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            headerTimer?.cancel()
            headerTimer = nil
            proxy.untrackRelay(self, forPath: file.path)
            self.task = nil
            guard !cancelled else { return }
            connection.stateUpdateHandler = nil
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

#if os(tvOS) || os(iOS) || os(macOS)
public import AppCore
public import JellyfinAPI
public import Observation
public import PlaybackCore
#if canImport(UIKit)
public import UIKit
#else
public import AppKit
#endif
import CoreGraphics
import Foundation
import Instrumentation
import os
@preconcurrency import VLCKit

/// The VLCKit backend: everything AVPlayer doesn't take (MKV, ASS/SSA, PGS,
/// DTS, TrueHD, MPEG-2, VC-1, AV1, …) and any item AVPlayer fails on.
/// VLCKit owns demux, decode, A/V sync, rendering and subtitles; this class
/// only adapts it to `PlayerEngine` and maps Jellyfin stream indexes to
/// VLC's tracks.
@MainActor
@Observable
public final class VLCEngine: PlayerEngine {
    public let kind: EngineKind = .vlc
    public private(set) var status: PlaybackStatus = .idle
    public private(set) var currentTime: Duration = .zero
    public private(set) var duration: Duration?
    public private(set) var rate: Float = 1
    public private(set) var audioTracks: [MediaTrack] = []
    public private(set) var selectedAudioTrack: Int?
    public let rendersSubtitles = true
    public let prefersSerialSeeks = false
    public private(set) var activeSubtitleTrack: String?
    public private(set) var videoFormat: VideoFormatInfo?
    public private(set) var stats = EngineStats()
    @ObservationIgnored public private(set) var lastSeekFrameAt: ContinuousClock.Instant?

    public var playheadNow: Duration { Self.duration(player?.time) ?? currentTime }
    public var videoView: PlatformView { surface }
    #if os(iOS)
    public var pictureInPicture: PictureInPicture? { floating.pip }
    @ObservationIgnored private let floating: VLCFloating
    #else
    /// The TV has none; VLCKit's Mac build has no Picture in Picture.
    public let pictureInPicture: PictureInPicture? = nil
    #endif

    @ObservationIgnored private var player: VLCMediaPlayer?
    @ObservationIgnored private let surface: VLCSurface
    @ObservationIgnored private let events = Events()
    @ObservationIgnored private var plan: PlaybackPlan?
    /// URL VLCKit actually opened (the `127.0.0.1` proxy URL for remote
    /// streams and patched MKVs, else `plan.url`).
    @ObservationIgnored private var servedURL: URL?
    @ObservationIgnored private var firstFrameSpan: Span?
    @ObservationIgnored private var loggedBadClock = false
    @ObservationIgnored private var heldAtStart = false
    @ObservationIgnored private let started = PendingThrowingContinuation<Void>()
    @ObservationIgnored private var sawOpening = false
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var lastBuffering: Float = 0
    @ObservationIgnored private var seekTarget: Duration?
    @ObservationIgnored private let seekWaiter = PendingContinuation<Void>(fallback: ())
    @ObservationIgnored private var hasPlayed = false
    /// Stopped on purpose, to open the item again (not its end).
    @ObservationIgnored private var reopening = false
    @ObservationIgnored private var reopenTask: Task<Void, Never>?
    @ObservationIgnored private var startTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var heldReleaseTask: Task<Void, Never>?
    @ObservationIgnored private var routeCheckTask: Task<Void, Never>?
    /// Whether it should be playing: what a reopen goes back to.
    @ObservationIgnored private var wantsPlay = false
    /// When it was paused: a connection left that long may be gone.
    @ObservationIgnored private var pausedAt: Date?
    /// Times this item's stream went away mid-way and was opened again.
    @ObservationIgnored private var lostStreamReopens = 0
    /// Paused longer than this, Play opens the item again where it was: the
    /// server has closed the connection by then (overnight, it always has).
    static let staleAfter: TimeInterval = 120
    @ObservationIgnored private var startsPaused = false
    /// Resume point the opening seek is heading for (nil once reached).
    @ObservationIgnored private var startTarget: Duration?
    /// The opening seek sent again once (it hadn't landed).
    @ObservationIgnored private var startSeekResent = false
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    /// The hardware decoder gave nothing for this item: decode it in software
    /// from here on (see `watchDecoder`).
    @ObservationIgnored private var softwareDecode = false
    /// The clock follows the audio output (AirPlay, Bluetooth), not the
    /// system clock: see `load`.
    @ObservationIgnored private var followsAudio = false
    /// The speakers' delay when the item opened, and whether the picture's
    /// clock has been set again for the one they turned out to have.
    @ObservationIgnored private var openedLatency: TimeInterval = 0
    @ObservationIgnored private var resynced = false
    /// Opened held (`:start-paused`, prepared ahead of Play).
    @ObservationIgnored private var openedHeld = false
    @ObservationIgnored private var routeObservers: [any NSObjectProtocol] = []

    private static let log = Perf.logger("vlc-engine")
    /// Serial queue for releasing `VLCMediaPlayer` off-main after proxy streams
    /// are closed, so rapid open/close churn never piles up concurrent teardowns.
    private static let teardownQueue = DispatchQueue(label: "vlc.teardown", qos: .utility)

    public init(subtitleStyle: VLCSubtitleStyle) {
        // Diagnostics: `-vlcPlayerOptions "opt1=x opt2"` (A/B-testing
        // player-level options — the video output — on a device; written
        // without their dashes, which the argument parser would take as flags).
        let extra = (UserDefaults.standard.string(forKey: "vlcPlayerOptions") ?? "").split(separator: " ").map { $0.hasPrefix("-") ? String($0) : "--" + $0 }
        let player = VLCMediaPlayer(options: subtitleStyle.options + extra)
        self.player = player
        if Silence.on { player.audio?.isMuted = true }
        #if os(iOS)
        let floating = VLCFloating()
        self.floating = floating
        surface = VLCSurface(floating: floating)
        #else
        surface = VLCSurface()
        #endif
        if !extra.isEmpty { TraceFile.write("vlc", "player options: \(extra.joined(separator: " "))") }
        if ProcessInfo.processInfo.arguments.contains("-vlcLog") {   // VLC's own log (diagnostics)
            // `-traceStderr` too: to the console (streams back through a device
            // launch; copying files off a busy TV hangs). Else a file to pull.
            if TraceFile.enabled && !ProcessInfo.processInfo.arguments.contains("-traceStderr") {
                let url = TraceFile.directory.appending(path: "vlc.log")
                try? FileManager.default.createDirectory(at: TraceFile.directory, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                if let handle = try? FileHandle(forWritingTo: url) {
                    let logger = VLCFileLogger(fileHandle: handle)
                    logger.level = .debug
                    player.libraryInstance.loggers = [logger]
                }
            } else {
                let logger = VLCConsoleLogger()
                logger.level = .debug
                player.libraryInstance.loggers = [logger]
            }
        }
        #if canImport(UIKit)
        surface.backgroundColor = .black
        #else
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.black.cgColor
        // A size from the start: VLCKit's OpenGL view asserts on drawing at 0×0
        // (the Mac app aborted); the host resizes it to the window once laid out.
        surface.frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
        #endif
        player.drawable = surface
        player.timeChangeUpdateInterval = 0.1     // default 1 s: the on-screen clock would lag
        events.engine = self
        player.delegate = events
        #if os(iOS)
        floating.media.engine = self
        #endif
        stats.engineName = "VLCKit"
        routeObservers = AudioRoute.changes.map { name in
            return NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.audioRouteChanged() }
            }
        }
    }

    /// Where the sound goes, read while it plays (only then is it true): the
    /// sound moved to (or off) AirPlay or Bluetooth, or turned out to be
    /// there all along. Kept for the next item; if the clock it needs
    /// changed, the item again from where it is (about a second).
    private func audioRouteChanged() {
        guard status == .playing else { return }
        let delayed = AudioRoute.isDelayed
        AudioRoute.lastPlayedDelayed = delayed
        guard delayed != followsAudio, plan != nil else {
            // The same clock, but AirPlay's delay only shows once sound plays
            // (it reads as HDMI's before): the picture waits on a clock set for
            // the old delay and drops nearly every frame, black until a seek.
            // One seek where it is sets the clock again.
            // Opened held (got ready ahead of Play) on the delayed speakers, the
            // same: the audio starts two seconds behind a clock that ran on,
            // and nearly every frame was dropped with no sound — once a seek.
            if delayed, followsAudio, !resynced, abs(AudioRoute.outputLatency - openedLatency) > 0.25 || openedHeld {
                resynced = true
                let at = currentTime
                TraceFile.write("vlc", (openedHeld ? "got ready ahead on delayed speakers" : "audio delay \(Int(openedLatency * 1000)) → \(Int(AudioRoute.outputLatency * 1000)) ms since opening") + ": the picture's clock set again at \(Int(at.seconds)) s")
                Task { [weak self] in await self?.seek(to: at) }
            }
            return
        }
        let resume = status == .playing
        let at = max(currentTime, startTarget ?? .zero)
        TraceFile.write("vlc", "audio now to \(AudioRoute.description): again from \(Int(at.seconds)) s with the clock \(delayed ? "following the audio" : "on the system clock")")
        reopen(at: at, autoplay: resume)
    }

    /// The item again from `at`, on a new connection. The stop this makes
    /// isn't the item ending. VLC stops in the background: opening the next
    /// one before it has lost the opening seek, and the film started again
    /// from 0:00 (every reopen: a long pause, the software decoder, AirPlay).
    /// So: stop, wait for it, then open.
    private func reopen(at: Duration, autoplay: Bool) {
        guard !reopening, player != nil, var next = plan else { return }
        next.startPosition = at
        reopening = true
        statsTask?.cancel()
        startTimeoutTask?.cancel()
        heldReleaseTask?.cancel()
        markReopening()
        // Drop any stalled loopback/upstream relay first so VLC's stop finishes
        // in milliseconds instead of waiting on a dead WAN socket.
        SeekHeadProxy.shared.cancelStreams(for: servedURL)
        reopenTask?.cancel()
        reopenTask = Task { [weak self] in
            guard let self else { return }
            // A stop that doesn't finish (VLC waiting on a stalled stream or
            // decoder — 36 s on a Bedroom TV) leaves this player unusable: a
            // new item opened on it never starts. Say so, and the player
            // starts again on a fresh one.
            guard await self.stopAndWait() else {
                guard !Task.isCancelled, self.player != nil else { return }
                TraceFile.write("vlc", "the stop didn't finish in 3 s: this player is stuck")
                self.reopening = false
                self.status = .failed("Playback stopped responding")
                return
            }
            guard !Task.isCancelled, self.player != nil else { return }
            do {
                try await self.load(next, autoplay: autoplay)
            } catch is CancellationError {
                self.reopening = false
            } catch {
                self.reopening = false
                guard self.player != nil else { return }
                self.status = .failed(error.localizedDescription)
            }
        }
    }

    @ObservationIgnored private let stopped = PendingContinuation<Bool>(fallback: false)

    /// `player.stop()`, and back once VLC says it has: true, or false when
    /// it hasn't after 3 s.
    private func stopAndWait() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            guard let player else { c.resume(returning: true); return }
            stopped.store(c)
            player.stop()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.stopped.resume(returning: false)
            }
        }
    }

    /// Opening the item again from where it is: a floating picture closes
    /// with the video output, and the player's screen comes back for it.
    /// (VLC can keep the output for the next open, and then nothing closes:
    /// the mark goes after a while.)
    private func markReopening() {
        #if os(iOS)
        floating.reopening = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.floating.reopening = false
        }
        #endif
    }

    /// PiP's window reads the time, length and playing state.
    private func updateFloating() {
        #if os(iOS)
        floating.update(time: currentTime, length: duration, playing: status.isActive)
        #endif
    }

    // MARK: Load

    public func load(_ plan: PlaybackPlan, autoplay: Bool) async throws {
        self.plan = plan
        if !reopening { lostStreamReopens = 0 }
        wantsPlay = autoplay
        pausedAt = nil
        status = .loading
        firstFrameSpan = Span(.timeToFirstFrame)
        stats.method = plan.method.rawValue
        stats.notes = plan.reasons
        #if os(macOS)
        stats.notes.append("No Picture in Picture: VLCKit's Mac build has none")
        #endif
        duration = plan.item.runtime
        videoFormat = Self.formatInfo(plan.mediaSource.videoStream)
        stats.video = videoFormat?.summary ?? "—"
        stats.audio = plan.selectedAudio.map { "\($0.displayTitle ?? $0.codec ?? "") · VLCKit" } ?? "—"
        audioTracks = plan.mediaSource.audioStreams.filter { $0.isExternal != true }.map { s in
            MediaTrack(id: s.index, title: s.displayTitle ?? s.language ?? s.codec ?? "Audio", language: s.language, codec: s.codec, isDefault: s.isDefault == true)
        }
        selectedAudioTrack = plan.selectedAudio?.index

        // Remote HTTP(S) streams always go through the local URLSession proxy
        // (TLS 1.3, HTTP/2 & HTTP/3, Happy Eyeballs, warm connection reuse,
        // inline MKV SeekHead fixing with zero extra probe round-trip). On LAN,
        // only MKVs whose SeekHead lists Cues before Tracks use the proxy.
        let remote = !plan.url.isOnLocalNetwork
        let isMatroska = Self.isMatroska(plan.mediaSource.container)
        let isHTTP = plan.url.scheme?.hasPrefix("http") == true
        let isHLS = plan.url.pathExtension.lowercased() == "m3u8"
        let url: URL
        if isHTTP && !isHLS && (remote || (isMatroska && plan.method == .directPlay)) {
            url = await SeekHeadProxy.shared.served(plan.url, isMatroska: isMatroska)
        } else {
            url = plan.url
        }
        guard !Task.isCancelled, let player else { throw CancellationError() }
        servedURL = url
        guard let media = VLCMedia(url: url) else { throw VLCEngineError.cannotOpen }
        // On the chosen audio track, with no subtitle until the player
        // selects one. (No `:start-time`: VLC 4 makes it the clip's in-point,
        // so the clock, the length and every later seek become relative to
        // it. A seek right after play() starts there instead.)
        if let index = plan.audioStreamIndex, let n = audioOrder(of: index) { media.addOption(":audio-track=\(n)") }
        media.addOption(":sub-track=-1")
        // Half a second ahead is plenty on the home network. Over the internet
        // the URLSession proxy buffers up to 8 MiB ahead of VLC, so 1.5 s of
        // PTS caching starts twice as fast as 3 s while still absorbing jitter.
        media.addOption(":network-caching=\(remote ? 1500 : 500)")
        // Auto-reconnect on unexpected EOF mid-stream over WAN (Range resume).
        if remote { media.addOption(":http-reconnect") }
        // The clock runs on the system clock, not the audio output: after a
        // seek VLC otherwise waits ~1 s for the audio output to restart before
        // the picture moves (measured on an Apple TV 4K: ±10 s skip 1.9 s →
        // 0.76 s). VLC keeps sync by resampling audio slightly when needed.
        // Not over AirPlay or Bluetooth: they hold back a second or two of
        // audio, far past what resampling covers, and VLC threw the late
        // audio away again and again (sound cutting on and off to a Sonos).
        // There the clock follows the audio output, and the picture waits for it.
        followsAudio = AudioRoute.isDelayed || AudioRoute.lastPlayedDelayed
        openedLatency = AudioRoute.outputLatency
        resynced = false
        openedHeld = !autoplay
        media.addOption(followsAudio ? ":clock-master=audio" : ":clock-master=monotonic")
        TraceFile.write("vlc", "audio to \(AudioRoute.description); clock \(followsAudio ? (AudioRoute.isDelayed ? "follows the audio" : "follows the audio (delayed when sound last played)") : "system")")
        AudioSessionReport.write("opening")
        // Read ahead further and treat forward seeks within it as reads, not
        // new HTTP requests: ±10 s skips 0.96 → 0.70 s on an Apple TV 4K.
        // Over the internet, keep VLC's own prefetch modest (16 MiB on top of
        // the proxy's 8 MiB read-ahead) and issue Range requests promptly for
        // forward seeks past 512 KiB (reusing URLSession's warm connection).
        #if os(iOS)
        let lanPrefetchKiB = 32768                               // 32 MiB on phone/iPad
        #else
        let lanPrefetchKiB = 65536                               // 64 MiB on TV/Mac
        #endif
        media.addOption(":prefetch-buffer-size=\(remote ? 16384 : lanPrefetchKiB)")
        media.addOption(":prefetch-seek-threshold=\(remote ? 524288 : 16777216)")
        // MKV: seek with the file's Cues. VLC's default MKV demuxer treats
        // them as unconfirmed and, over HTTP (no fast seek to check them),
        // seeks from the first cluster instead — reading everything up to a
        // resume point: 15 min into a 1 GB file failed after 20 s; trusted,
        // 0.8 s (Apple TV 4K).
        if Self.isMatroska(plan.mediaSource.container) { media.addOption(":demux=mkv_trusted") }
        // AVI: FFmpeg's reader. VLC's own works out display times from the
        // decode times AVI carries, and with packed-B-frame DivX/Xvid (most
        // older AVIs) they come out a frame or two early — "picture is too
        // late", and over half the frames dropped (an SD sitcom at 15 fps on
        // an Apple TV 4K). FFmpeg's unpacks them: every frame, none late.
        if Self.isAVI(plan.mediaSource.container) { media.addOption(":demux=avformat") }
        // MPEG-4 Part 2 (DivX, Xvid, DivX 3, H.263): VLC's software decoder.
        // VLCKit hands it to VideoToolbox, which rejected real DivX/Xvid files
        // ("bad data", the session restarted over and over) and showed
        // nothing; FFmpeg decodes SD MPEG-4 with room to spare.
        // Interlaced H.264 too: VideoToolbox hands field-coded streams over a
        // field at a time, twice the frame rate, and most were dropped (a
        // 1080i25 film at 20 fps); in software, every frame.
        let video = plan.mediaSource.videoStream
        let h264 = (video?.codec ?? "").lowercased() == "h264"
        let interlacedH264 = h264 && video?.isInterlaced == true
        // 10-bit H.264: no Apple decoder has it; VLC found that out after ~8 s
        // of trying (and a restart in software from there failed to show).
        let tenBitH264 = h264 && (video?.bitDepth ?? 8) > 8
        if Self.isMPEG4Part2(video?.codec) || interlacedH264 || tenBitH264 || softwareDecode { media.addOption(":codec=avcodec") }
        // Diagnostics: `-vlcMediaOptions ":opt1 :opt2"` (A/B-testing VLC options on a device).
        for option in (UserDefaults.standard.string(forKey: "vlcMediaOptions") ?? "").split(separator: " ") {
            media.addOption(String(option))
        }
        // Prepared-but-held: VLC opens, shows the first frame and waits for
        // play(). It reports "playing" and then "paused"; loading is done at
        // the pause — a play() sent before it would be swallowed by it.
        if !autoplay { media.addOption(":start-paused") }
        startsPaused = !autoplay
        heldAtStart = !autoplay
        loadGeneration += 1
        let generation = loadGeneration
        sawOpening = false
        lastBuffering = 0
        player.media = media

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            started.store(c)
            player.play()
            if Silence.on { player.audio?.isMuted = true }
            startSeekResent = false
            if plan.startPosition > .zero {
                startTarget = plan.startPosition
                player.time = VLCTime(int: Int32(clamping: Int64(plan.startPosition.milliseconds)))
            }
            startTimeoutTask?.cancel()
            startTimeoutTask = Task { [weak self] in  // never hang a play request
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.loadGeneration == generation, self.started.isPending else { return }
                let readBytes = self.player?.media?.statistics.readBytes ?? 0
                let vlcState = self.player?.state.rawValue ?? -1
                TraceFile.write("vlc", "start timed out after 20 s (state \(vlcState), buffering \(Int(self.lastBuffering * 100))%, read \(readBytes) B, startsPaused \(self.startsPaused))")
                SeekHeadProxy.shared.cancelStreams(for: self.servedURL)
                self.player?.stop()
                self.status = .failed(VLCEngineError.timedOut.localizedDescription)
                self.finishStart(throwing: VLCEngineError.timedOut)
            }
        }
        startStats()
    }

    /// Already decoded in software (the watchdog has nothing to switch to).
    nonisolated static func decodesInSoftware(_ plan: PlaybackPlan?) -> Bool {
        guard let v = plan?.mediaSource.videoStream else { return false }
        let h264 = (v.codec ?? "").lowercased() == "h264"
        return isMPEG4Part2(v.codec) || (h264 && (v.isInterlaced == true || (v.bitDepth ?? 8) > 8))
    }

    nonisolated static func isMPEG4Part2(_ codec: String?) -> Bool {
        ["mpeg4", "msmpeg4", "msmpeg4v1", "msmpeg4v2", "msmpeg4v3", "h263", "divx", "xvid", "mp4v"].contains((codec ?? "").lowercased())
    }

    nonisolated static func isAVI(_ container: String?) -> Bool {
        (container ?? "").lowercased().split(separator: ",").contains { $0 == "avi" || $0 == "divx" }
    }

    nonisolated static func isMatroska(_ container: String?) -> Bool {
        (container ?? "").lowercased().split(separator: ",").contains { $0 == "mkv" || $0 == "webm" || $0 == "matroska" }
    }

    private func finishStart(throwing error: (any Error)? = nil) {
        startTimeoutTask?.cancel()
        startTimeoutTask = nil
        heldReleaseTask?.cancel()
        heldReleaseTask = nil
        if let error {
            started.resume(throwing: error)
        } else {
            started.resume(returning: ())
        }
    }

    // MARK: Transport

    public func play() {
        wantsPlay = true
        if servedURL?.host() == "127.0.0.1" {
            Task { await SeekHeadProxy.shared.ensureListening() }
        }
        if let since = pausedAt, Date.now.timeIntervalSince(since) > Self.staleAfter, status == .paused {
            TraceFile.write("vlc", "paused \(Int(Date.now.timeIntervalSince(since) / 60)) min: again from \(Int(currentTime.seconds)) s on a new connection")
            reopen(at: currentTime, autoplay: true)
            return
        }
        pausedAt = nil
        player?.play()
        if Silence.on { player?.audio?.isMuted = true }
    }

    public func pause() {
        wantsPlay = false
        pausedAt = .now
        player?.pause()
        status = .paused
        updateFloating()
    }

    public func setRate(_ rate: Float) {
        self.rate = rate
        player?.rate = rate
    }

    public func seek(to time: Duration) async {
        guard let player else { return }
        let span = Span(.seekLatency)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            seekTarget = time
            seekWaiter.store(c)                          // a newer seek supersedes
            player.time = VLCTime(int: Int32(clamping: Int64(time.milliseconds)))
            Task { [weak self] in                         // bounded: never wedge the UI
                try? await Task.sleep(for: .seconds(3))
                self?.finishSeek(target: time)
            }
        }
        currentTime = time
        span.end()
    }

    private func finishSeek(target: Duration) {
        guard seekTarget == target, seekWaiter.isPending else { return }
        seekTarget = nil
        lastSeekFrameAt = .now
        seekWaiter.resume(returning: ())
    }

    public func stop() {
        #if os(iOS)
        if floating.pip.isActive { floating.pip.stop() }
        floating.closed()
        #endif
        for observer in routeObservers { NotificationCenter.default.removeObserver(observer) }
        routeObservers.removeAll()
        reopenTask?.cancel()
        reopenTask = nil
        startTimeoutTask?.cancel()
        startTimeoutTask = nil
        heldReleaseTask?.cancel()
        heldReleaseTask = nil
        routeCheckTask?.cancel()
        routeCheckTask = nil
        statsTask?.cancel()
        statsTask = nil
        thumbnailer?.delegate = nil
        thumbnailer?.cancel()
        thumbnailer = nil
        thumbnailWaiter.cancel()
        seekTarget = nil
        seekWaiter.cancel()
        stopped.cancel()
        finishStart(throwing: CancellationError())
        let dyingURL = servedURL
        servedURL = nil
        SeekHeadProxy.shared.cancelStreams(for: dyingURL)
        if let p = player {
            player = nil
            p.delegate = nil
            // Keep `surface` alive until `VLCMediaPlayer` has fully stopped
            // and released its video output off-main, then drop `surface` back
            // on the main thread so UIView/NSView never deallocates off-main.
            nonisolated(unsafe) let dying: VLCMediaPlayer? = p
            let retainedSurface = surface
            Self.teardownQueue.async {
                var ref = dying
                ref?.stop()
                ref = nil
                DispatchQueue.main.async {
                    _ = retainedSurface
                }
            }
        }
        status = .idle
    }

    public func setVolume(_ volume: Float) {
        player?.audio?.volume = Int32(max(0, min(1, volume)) * 100)
    }

    // MARK: Tracks (Jellyfin stream index ↔ VLC track, by order within type)

    public func selectAudio(_ streamIndex: Int) async {
        guard let player, let n = audioOrder(of: streamIndex), n < player.audioTracks.count else { return }
        player.audioTracks[n].isSelectedExclusively = true
        selectedAudioTrack = streamIndex
    }

    public func selectSubtitle(_ stream: MediaStream?, external: URL?) async {
        defer { refreshActiveSubtitle() }
        guard let player else { return }
        guard let stream else {
            player.deselectAllTextTracks()
            return
        }
        if let external {
            sidecarStream = stream.index
            let before = player.textTracks.count
            player.addPlaybackSlave(external, type: .subtitle, enforce: true)
            // VLC adds the file's track a moment later (later still when
            // paused) and doesn't always select it: wait for it, then do.
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(150))
                guard let player = self.player else { return }
                if player.textTracks.count > before, let added = player.textTracks.last {
                    if !added.isSelected { added.isSelectedExclusively = true }
                    break
                }
            }
            return
        }
        let embedded = (plan?.mediaSource.subtitleStreams ?? []).filter { $0.isExternal != true }
        guard let n = embedded.firstIndex(where: { $0.index == stream.index }), n < player.textTracks.count else { return }
        player.textTracks[n].isSelectedExclusively = true
    }

    /// A sidecar file's stream, once added (VLC lists it after the file's own tracks).
    @ObservationIgnored private var sidecarStream: Int?

    /// Read from VLC each time: it can select a track by itself (an MKV's
    /// default ASS, with `:sub-track=-1` and nothing asked for).
    public var drawnSubtitleStream: Int? {
        guard let player, let n = player.textTracks.firstIndex(where: { $0.isSelected }) else { return nil }
        let embedded = (plan?.mediaSource.subtitleStreams ?? []).filter { $0.isExternal != true }
        return n < embedded.count ? embedded[n].index : sidecarStream
    }

    /// What VLC itself says is selected (tracks can appear a moment after open).
    private func refreshActiveSubtitle() {
        activeSubtitleTrack = player?.textTracks.first { $0.isSelected }?.trackName
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self else { return }
            self.activeSubtitleTrack = self.player?.textTracks.first { $0.isSelected }?.trackName
        }
    }

    // MARK: Scrub thumbnails

    @ObservationIgnored private var thumbnailer: VLCMediaThumbnailer?
    @ObservationIgnored private let thumbnailWaiter = PendingContinuation<CGImage?>(fallback: nil)
    @ObservationIgnored private let thumbnailEvents = ThumbnailEvents()

    /// One at a time (each opens the stream); a newer request replaces a
    /// waiting one, so dragging never builds a backlog. Skipped on remote WAN
    /// streams (trickplay sheets cover scrubbing there without spawning extra
    /// libvlc instances, hardware decoders, and parallel HTTP streams).
    public func thumbnail(at time: Duration) async -> CGImage? {
        guard let plan, player != nil else { return nil }
        if !plan.url.isFileURL && !plan.url.isOnLocalNetwork { return nil }
        guard let media = VLCMedia(url: servedURL ?? plan.url) else { return nil }
        if Self.isMatroska(plan.mediaSource.container) { media.addOption(":demux=mkv_trusted") }
        // AVI: FFmpeg's reader. VLC's own works out display times from the
        // decode times AVI carries, and with packed-B-frame DivX/Xvid (most
        // older AVIs) they come out a frame or two early — "picture is too
        // late", and over half the frames dropped (an SD sitcom at 15 fps on
        // an Apple TV 4K). FFmpeg's unpacks them: every frame, none late.
        if Self.isAVI(plan.mediaSource.container) { media.addOption(":demux=avformat") }
        // MPEG-4 Part 2 (DivX, Xvid, DivX 3, H.263): VLC's software decoder.
        // VLCKit hands it to VideoToolbox, which rejected real DivX/Xvid files
        // ("bad data", the session restarted over and over) and showed
        // nothing; FFmpeg decodes SD MPEG-4 with room to spare.
        // Interlaced H.264 too: VideoToolbox hands field-coded streams over a
        // field at a time, twice the frame rate, and most were dropped (a
        // 1080i25 film at 20 fps); in software, every frame.
        let video = plan.mediaSource.videoStream
        let h264 = (video?.codec ?? "").lowercased() == "h264"
        let interlacedH264 = h264 && video?.isInterlaced == true
        // 10-bit H.264: no Apple decoder has it; VLC found that out after ~8 s
        // of trying (and a restart in software from there failed to show).
        let tenBitH264 = h264 && (video?.bitDepth ?? 8) > 8
        if Self.isMPEG4Part2(video?.codec) || interlacedH264 || tenBitH264 || softwareDecode { media.addOption(":codec=avcodec") }   // see load()
        media.addOption(":no-audio")
        thumbnailer?.delegate = nil
        thumbnailer?.cancel()
        thumbnailer = nil
        thumbnailWaiter.cancel()
        return await withCheckedContinuation { continuation in
            thumbnailWaiter.store(continuation)
            let t = VLCMediaThumbnailer(media: media, andDelegate: thumbnailEvents)
            t.thumbnailWidth = 480
            t.thumbnailHeight = 270
            t.snapshotTime = VLCTime(int: Int32(clamping: Int64(time.milliseconds)))
            t.preciseSeek = false
            t.hardwareDecodingEnabled = true
            thumbnailer = t
            thumbnailEvents.done = { [weak self, weak t] source, image in
                guard let self, let t, source === t, self.thumbnailer === t else { return }
                self.thumbnailer = nil
                self.thumbnailWaiter.resume(returning: image)
            }
            t.fetchThumbnail()
        }
    }

    private func audioOrder(of streamIndex: Int) -> Int? {
        plan?.mediaSource.audioStreams.filter { $0.isExternal != true }.firstIndex { $0.index == streamIndex }
    }

    // MARK: Events (main queue)

    fileprivate func stateChanged(_ state: VLCMediaPlayerState) {
        guard let player else { return }
        TraceFile.write("vlc", "state \(state.rawValue) at \(player.time.value?.intValue ?? -1) ms")
        defer { updateFloating() }
        switch state {
        case .opening:
            sawOpening = true
            if hasPlayed, status != .paused { status = .buffering }
        case .playing:
            hasPlayed = true
            reopening = false
            // The opening seek, if it didn't land (it's sent as play() starts,
            // and VLC can drop it): again now it's playing.
            if let target = startTarget, !startSeekResent, let now = Self.duration(player.time), now < target - .seconds(3) {
                startSeekResent = true
                TraceFile.write("vlc", "opening seek didn't land (at \(Int(now.seconds)) s, asked \(Int(target.seconds)) s): again")
                player.time = VLCTime(int: Int32(clamping: Int64(target.milliseconds)))
            }
            if startsPaused && started.isPending {
                // Waiting for `:start-paused`'s `.paused` transition; guard
                // against VLC 4 dropping `.paused` (e.g. after an opening seek)
                // so a held start can never deadlock until the 20 s timeout.
                let generation = loadGeneration
                heldReleaseTask?.cancel()
                heldReleaseTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(2500))
                    guard !Task.isCancelled, let self, self.loadGeneration == generation, self.started.isPending else { return }
                    TraceFile.write("vlc", "held start stayed playing without pausing: continuing")
                    self.startsPaused = false
                    self.status = .playing
                    self.finishStart()
                }
                return
            }
            status = .playing
            finishStart()
            // The route is only true once sound plays (AirPlay reads as HDMI
            // before): read it again then, in case no notification says so.
            routeCheckTask?.cancel()
            routeCheckTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
                self?.audioRouteChanged()
            }
        case .paused:
            reopening = false
            status = .paused
            finishStart()
        case .stopping:
            // Wait for `.stopped` before tearing down or reopening so we never
            // race VLC's own shutdown sequence.
            break
        case .stopped:
            if stopped.resume(returning: true) { return }
            // VLC 4 often reports `.opening → .stopping → .stopped` (with no
            // `.error`) when a stream fails to connect or open. Fail fast
            // instead of sitting idle until the 20 s start timeout.
            if started.isPending, !reopening, sawOpening {
                let message = "VLCKit could not open this stream"
                TraceFile.write("vlc", "stopped while opening (no error state): failing start immediately")
                Self.log.error("\(message, privacy: .public)")
                status = .failed(message)
                finishStart(throwing: VLCEngineError.playbackFailed)
                return
            }
            guard hasPlayed, !reopening else { return }
            // Stopped well before the end: the connection went (a long pause,
            // the server restarted), not the item. Open it again from there.
            if let length = duration, currentTime < length - .seconds(60), lostStreamReopens < 2 {
                lostStreamReopens += 1
                TraceFile.write("vlc", "stopped at \(Int(currentTime.seconds)) s of \(Int(length.seconds)): the stream went away — again from there")
                reopen(at: currentTime, autoplay: wantsPlay)
                return
            }
            status = .ended
        case .nothingSpecial:
            break
        case .error:
            reopening = false
            let message = "VLCKit could not play this item"
            Self.log.error("\(message, privacy: .public)")
            status = .failed(message)
            finishStart(throwing: VLCEngineError.playbackFailed)
        @unknown default:
            break
        }
    }

    fileprivate func bufferingChanged(_ progress: Float) {
        let prev = lastBuffering
        lastBuffering = progress
        if started.isPending, (progress == 0 && prev != 0) || (progress >= 1 && prev < 1) {
            TraceFile.write("vlc", "buffering \(Int(progress * 100))%")
        }
    }

    fileprivate func timeChanged() {
        guard let player, var now = Self.duration(player.time) else { return }
        defer { updateFloating() }
        // Opened held (`:start-paused`, a prepared item) on the monotonic
        // clock, VLC's `time` after play() can be the system clock's, not the
        // file's — hours into a 20-minute clip (seen in the simulator, and
        // reported to the server as progress). Past the end it can't be
        // right: the position along the file (0…1) is.
        if let length = duration, now > length + .seconds(2) {
            now = .milliseconds(Int64(Double(player.position) * length.milliseconds))
            // After a held start (`:start-paused`) the picture can stay on its
            // first frame too (seen in the simulator): one seek to where it is
            // sets the clock to the file's again. Only then — a real Apple TV
            // didn't need it, and a seek as playback starts isn't free.
            if heldAtStart {
                heldAtStart = false
                player.time = VLCTime(int: Int32(clamping: Int64(now.milliseconds)))
                TraceFile.write("vlc", "clock wrong after a held start: re-seek to \(Int(now.milliseconds)) ms")
            }
            if !loggedBadClock {
                loggedBadClock = true
                let reported = Self.duration(player.time)?.seconds ?? -1
                Self.log.error("VLC clock \(reported, privacy: .public) s past the end (\(length.seconds, privacy: .public) s): using its position instead")
                TraceFile.write("vlc", "clock \(Int(reported)) s past the end (\(Int(length.seconds)) s): using its position")
            }
        }
        // Until the opening seek lands, the clock still shows the file's
        // start: hold the resume point (no 0:00 flash, no early "first frame").
        if let target = startTarget {
            // (A target past the end never lands: let the clock go.)
            let reachable = duration.map { target < $0 } ?? true
            guard !reachable || now >= target - .seconds(3) else { currentTime = target; return }
            startTarget = nil
        }
        currentTime = now
        // "Playing" arrives before any picture; a video output with the
        // clock moving is the first frame on screen.
        if let span = firstFrameSpan, player.hasVideoOut || plan?.mediaSource.videoStream == nil {
            firstFrameSpan = nil
            let ms = span.end().milliseconds
            Self.log.info("First frame in \(ms, privacy: .public) ms")
            TraceFile.write("vlc", "First frame in \(Int(ms)) ms at \(Int(now.milliseconds)) ms (asked \(Int(plan?.startPosition.milliseconds ?? 0)))")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let player = self.player else { return }
                TraceFile.write("vlc", "clock 2 s later: \(player.time.value?.intValue ?? -1) ms, position \(player.position)")
                self.describeSurface()
            }
        }
        if duration == nil || duration == .zero, let length = Self.duration(player.media?.length), length > .zero { duration = length }
        // VLC reports the requested time straight away; the picture is back
        // once the clock moves on from it.
        if let target = seekTarget, seekWaiter.isPending, now > target + .milliseconds(40), now < target + .seconds(2) { finishSeek(target: target) }
    }

    private func startStats() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            var tick = 0
            var last: (decoded: Int, lost: Int, late: Int, shown: Int) = (0, 0, 0, 0)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let player = self.player, let media = player.media else { return }
                let s = media.statistics
                tick += 1
                // Every few seconds in the trace (10 by default): frames decoded, shown, dropped and late
                // over that time ("laggy" on a real TV is one of these).
                if tick % TraceFile.statsWindow == 0 {
                    let now = (decoded: Int(s.decodedVideo), lost: Int(s.lostPictures), late: Int(s.latePictures), shown: Int(s.displayedPictures))
                    TraceFile.write("vlc", "\(TraceFile.statsWindow) s: \(now.decoded - last.decoded) decoded, \(now.shown - last.shown) shown, \(now.lost - last.lost) dropped, \(now.late - last.late) late; \(String(format: "%.1f", Double(s.demuxBitrate) * 8)) Mb/s; rate \(player.rate)")
                    last = now
                }
                self.watchDecoder(decoded: Int(s.decodedVideo), bitrate: Double(s.demuxBitrate) * 8)
                self.stats.droppedFrames = Int(s.lostPictures)
                Metrics.shared.record(.droppedFrames, value: Double(s.lostPictures))
                self.stats.decodedFrames = Int(s.decodedVideo)
                if s.demuxBitrate > 0 { self.stats.bitrateMbps = Double(s.demuxBitrate) * 8 }     // bytes/µs → Mb/s
            }
        }
    }

    @ObservationIgnored private var decoderStall: (decoded: Int, seconds: Int) = (0, 0)

    /// VideoToolbox can turn a stream down — real DivX, some broadcast H.264:
    /// "bad data", the session restarted again and again, and nothing shown
    /// while the file kept arriving. Playing, data coming in, and not one
    /// frame decoded in 4 s: the item again from where it is, decoded in
    /// software (once; FFmpeg managed every such file on an Apple TV 4K).
    private func watchDecoder(decoded: Int, bitrate: Double) {
        // Only a decoder that has (next to) never produced a frame since this
        // item opened turned it down. One that has stalls only while the
        // stream refills — after a skip, or a resume with AirPlay's two
        // seconds and the buffer to fill — and calling that a refusal
        // reopened the item mid-way, which then didn't start.
        guard !softwareDecode, !Self.decodesInSoftware(plan), status == .playing, plan?.mediaSource.videoStream != nil,
              decoded < 30, !seekWaiter.isPending else { decoderStall = (decoded, 0); return }
        if decoded != decoderStall.decoded || bitrate < 0.2 { decoderStall = (decoded, 0); return }
        decoderStall.seconds += 1
        guard decoderStall.seconds >= 6, plan != nil else { return }
        softwareDecode = true
        let at = max(currentTime, startTarget ?? .zero)
        TraceFile.write("vlc", "no frames decoded in 6 s with data arriving: the hardware decoder turned it down — again in software from \(Int(at.seconds)) s")
        Self.log.notice("VideoToolbox decoded nothing in 6 s: software decode from \(at.seconds, privacy: .public) s")
        reopen(at: at, autoplay: true)
    }

    /// What VLC draws into (diagnostics): its views and layers and their
    /// pixel scale. `-vlcSurfaceScale <s>` sets that scale (test: drawing
    /// at 1080p on a 4K screen, the TV scaling up).
    private func describeSurface() {
        #if canImport(UIKit)
        let forced = UserDefaults.standard.object(forKey: "vlcSurfaceScale") as? Double
        func walk(_ v: UIView, _ depth: Int) {
            if let forced {
                v.contentScaleFactor = forced
                v.layer.contentsScale = forced
                v.layer.sublayers?.forEach { $0.contentsScale = forced }
            }
            TraceFile.write("vlc", String(repeating: "  ", count: depth) + "\(type(of: v)) \(Int(v.bounds.width))x\(Int(v.bounds.height)) @\(v.contentScaleFactor) layer \(type(of: v.layer))")
            v.subviews.forEach { walk($0, depth + 1) }
        }
        walk(surface, 0)
        #endif
    }

    // MARK: Helpers

    static func duration(_ time: VLCTime?) -> Duration? {
        guard let ms = time?.value?.int64Value else { return nil }
        return .milliseconds(ms)
    }

    /// From Jellyfin's stream metadata (drives the HUD; display-mode
    /// matching reads the same metadata directly).
    static func formatInfo(_ stream: MediaStream?) -> VideoFormatInfo? {
        guard let stream else { return nil }
        let t = stream.videoRangeType ?? ""
        let range: DynamicRange = t.hasPrefix("DOVI") ? .dolbyVision : t == "HDR10Plus" ? .hdr10Plus : t == "HDR10" ? .hdr10 : t == "HLG" ? .hlg : .sdr
        let codec = (stream.codec ?? "?").lowercased()
        return VideoFormatInfo(
            codec: codec, width: stream.width ?? 0, height: stream.height ?? 0,
            frameRate: stream.realFrameRate ?? stream.averageFrameRate ?? 24, dynamicRange: range,
            bitDepth: stream.bitDepth ?? 8, hardwareDecoded: ["h264", "hevc"].contains(codec), dolbyVisionProfile: stream.dvProfile
        )
    }

    public func setFillsScreen(_ fill: Bool) {
        player?.videoFitMode = fill ? .larger : .smaller
    }
}

public enum VLCEngineError: Error, LocalizedError {
    case cannotOpen, timedOut, playbackFailed
    public var errorDescription: String? {
        switch self {
        case .cannotOpen: "This stream can't be opened."
        case .timedOut: "It took too long to start."
        case .playbackFailed: "This file couldn't be played."
        }
    }
}

/// VLCMediaThumbnailer callbacks → main.
private final class ThumbnailEvents: NSObject, VLCMediaThumbnailerDelegate, @unchecked Sendable {
    nonisolated(unsafe) var done: (@MainActor (VLCMediaThumbnailer, CGImage?) -> Void)?

    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        nonisolated(unsafe) let source = mediaThumbnailer
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.done?(source, nil) } }
    }

    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        nonisolated(unsafe) let source = mediaThumbnailer
        let image = thumbnail
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.done?(source, image) } }
    }
}

/// VLCKit 4 calls its delegate on its own event thread; hop to main.
private final class Events: NSObject, VLCMediaPlayerDelegate, @unchecked Sendable {
    nonisolated(unsafe) weak var engine: VLCEngine?

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.engine?.stateChanged(newState) }
        }
    }

    func mediaPlayerBufferingChanged(_ progress: Float) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.engine?.bufferingChanged(progress) }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.engine?.timeChanged() }
        }
    }
}
#endif

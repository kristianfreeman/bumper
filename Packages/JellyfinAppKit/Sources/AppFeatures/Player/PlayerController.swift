import AppCore
import Companion
import CoreGraphics
import Foundation
import Instrumentation
import JellyfinAPI
import MediaPlayer
import Observation
import PlaybackCore
import VLCPlayback
import os
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Orchestrates one playback session: plan → display mode → engine →
/// reporting, plus everything around the picture (segments, subtitles,
/// trickplay, up-next).
@MainActor
@Observable
final class PlayerController {
    enum Phase: Equatable { case preparing, playing, failed(String), finished }

    private(set) var phase: Phase = .preparing
    /// Not moving yet: the open isn't over until the picture is (or it's
    /// paused). `.playing` comes first — AVPlayer's load returns at once.
    private(set) var isStarting = true
    private(set) var engine: (any PlayerEngine)?
    var plan: PlaybackPlan?
    private(set) var segments: [MediaSegment] = []
    private(set) var activeSegment: MediaSegment?
    private(set) var nextEpisode: BaseItem?
    /// The rest of the show after this episode: what Add to Up Next offers first.
    private(set) var followingEpisodes: [BaseItem] = []
    /// Like this one, from another show or a film (the server's Similar):
    /// Add to Up Next, and the end card's "something different".
    private(set) var similarItems: [BaseItem] = []
    /// At the credits (or the end): what now — keep going, something
    /// different, or done for tonight. Nil the rest of the time.
    private(set) var endCard: EndCard?
    var subtitleTrack: SubtitleTrack?
    var selectedSubtitle: Int?
    /// "Find Subtitles": the search and its results, and the found subtitle in use.
    var subtitleSearch: SubtitleSearchState = .idle
    var foundSubtitle: FoundSubtitle?
    private(set) var trickplay: TrickplayProvider?
    var subtitleText: String?
    /// Memory ran low while VLCKit drew ASS/SSA (`MemoryGuard`): for the
    /// rest of this item those tracks are the server's WebVTT, drawn by the
    /// app's overlay.
    private(set) var plainSubtitles = false
    /// A few words over the picture for a few seconds (the subtitle swap).
    private(set) var notice: String?

    @ObservationIgnored let request: PlaybackRequest
    @ObservationIgnored let app: AppModel
    @ObservationIgnored private var reporter: PlaybackReporter?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var skippedSegments: Set<String> = []
    @ObservationIgnored private var endCardTask: Task<Void, Never>?
    /// The end card came up for this item (it does once).
    @ObservationIgnored private var endCardOffered = false
    @ObservationIgnored private var sleepFading = false
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var memoryWatch: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private let totalSpan = Span("playback.tapToFrame")
    @ObservationIgnored private let openedAt = ContinuousClock.now
    @ObservationIgnored private var engineLoadedAt: ContinuousClock.Instant?
    /// Already fell back from remote direct play to server HLS: never bounce
    /// back to raw VLC direct play.
    @ObservationIgnored private var fellBackToTranscode = false
    private static let log = Perf.logger("player")

    init(request: PlaybackRequest, app: AppModel) {
        self.request = request
        self.app = app
        isBackground = request.background
        if request.quiet { PlaybackSweep.current = self }
        transport.target = self
        transport.log = { TraceFile.write("input", $0) }
        phonePlayPause = NotificationCenter.default.addObserver(forName: .companionPlayPause, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.transport.togglePlayPause(source: "iPhone") }
        }
    }

    var item: BaseItem { details ?? plan?.item ?? request.item }
    /// What plays when this one ends, as `finishedItem()` decides it: the
    /// next in the queue, else the next episode (with Play Next Episode on);
    /// in Background, round to the first episode again.
    var upNext: BaseItem? {
        if let next = request.sequence.first { return next }                 // a playlist: its next
        if isBackground { return nextEpisode ?? firstEpisode.flatMap { $0.id == item.id ? nil : $0 } }
        if app.queue.contains(item.id), let next = app.queue.next(after: item.id) { return next }
        return app.settings.autoplayNextEpisode ? nextEpisode : nil
    }
    /// Background: plays on and on (round to the first episode again) and
    /// tells the server nothing. Starts from the request; switched with
    /// `setBackground(_:)` while playing.
    private(set) var isBackground: Bool
    /// The show's first episode, where Background goes after the last.
    @ObservationIgnored private var firstEpisode: BaseItem?
    @ObservationIgnored private var client: JellyfinClient?
    /// The full item (year, rating, trickplay…): shelves and episode lists
    /// hand the player a lightweight one.
    private(set) var details: BaseItem?
    var benchTag: String? { app.options.benchTag }
    var subtitleOptions: [MediaStream] { plan?.mediaSource.subtitleStreams ?? [] }
    var audioOptions: [MediaTrack] { engine?.audioTracks ?? [] }

    // MARK: Lifecycle

    func start() async {
        guard let session = app.session else { return }
        if !request.quiet { app.player = self }
        ThemeMusic.shared.stop(fadeOut: .milliseconds(300))
        AppModel.ensureVideoAudioSession()
        let client = session.client
        // Request the TV mode switch immediately from what we already know.
        if !app.settings.matchContent { TraceFile.write("display", "matching is off in the app's settings") }
        if app.settings.matchContent {
            DisplayModeManager.request(for: request.item.mediaStreams?.first { $0.type == .video } ?? request.item.mediaSources?.first?.videoStream)
        }
        do {
            let matching = app.settings.matchContent
            var plan: PlaybackPlan
            var engine: any PlayerEngine
            let alreadyPlaying: Bool
            if let ready = await app.takePrepared(for: request) {
                // Opened and buffered while Play had focus: nothing left but to start.
                plan = ready.plan
                engine = ready.engine
                self.plan = plan
                self.engine = engine
                recordCrashBreadcrumb(force: true)
                TraceFile.write("player", "Plan: \(plan.engine.rawValue) \(plan.method.rawValue) — prepared")
                // The plan knows the stream (a shelf's item often has no frame
                // rate): ask with it, and wait for the TV's switch before the
                // picture moves — starting in ~80 ms, the switch came after.
                if matching {
                    DisplayModeManager.request(for: plan.mediaSource.videoStream)
                    await DisplayModeManager.waitForSwitch()
                }
                alreadyPlaying = false
            } else {
                let start = request.resume ? request.item.resumePosition : nil
                if let file = app.downloads?.localFile(for: request.item.id), let record = app.downloads?.record(request.item.id),
                   let source = record.item.mediaSources?.first(where: { $0.id == (request.mediaSourceId ?? record.mediaSourceId) }) ?? record.item.mediaSources?.first {
                    // Downloaded: the same player, from the file on this device.
                    plan = app.planner.localPlan(item: request.item, source: source, file: file, startPosition: start,
                                                 audioIndex: request.audioIndex, subtitleIndex: request.subtitleIndex == -1 ? nil : request.subtitleIndex)
                } else if let prewarmed = app.takePrewarmedPlan(for: request), let ready = try? await prewarmed.value {
                    plan = ready
                } else {
                    plan = try await app.planner.plan(
                        item: request.item, client: client, startPosition: start,
                        mediaSourceId: request.mediaSourceId, audioIndex: request.audioIndex,
                        subtitleIndex: request.subtitleIndex == -1 ? nil : request.subtitleIndex
                    )
                }
                self.plan = plan
                guard phase != .finished, !Task.isCancelled else { return }
                Self.log.info("Plan: \(plan.engine.rawValue, privacy: .public) \(plan.method.rawValue, privacy: .public) — \(plan.reasons.joined(separator: "; "), privacy: .public)")
                TraceFile.write("player", "Plan: \(plan.engine.rawValue) \(plan.method.rawValue) — \(plan.reasons.joined(separator: "; ")) — \(plan.url.path())")
                if matching { DisplayModeManager.request(for: plan.mediaSource.videoStream) }
                engine = app.makeEngine(plan.engine)
                self.engine = engine
                recordCrashBreadcrumb(force: true)
                // Only hold on `:start-paused` when overlapping with a real TV
                // HDMI mode switch on LAN; over the internet (or when tvOS
                // Match Content is off) start playing immediately so remote VLC
                // streams never stall waiting for `.paused`.
                #if os(tvOS)
                let holdForModeSwitch = matching
                    && (DisplayModeManager.matchingEnabled || DisplayModeManager.simulatedSwitch != nil)
                    && plan.url.isOnLocalNetwork
                #else
                let holdForModeSwitch = false
                #endif
                do {
                    async let modeSwitch: Void = holdForModeSwitch ? DisplayModeManager.waitForSwitch() : ()
                    try await engine.load(plan, autoplay: !holdForModeSwitch)
                    await modeSwitch
                    alreadyPlaying = !holdForModeSwitch
                } catch let directError where RemoteFallbackPolicy.shouldFallbackToTranscode(
                    error: directError,
                    engineKind: engine.kind,
                    planMethod: plan.method,
                    isOnLocalNetwork: plan.url.isOnLocalNetwork,
                    allowsTranscoding: app.planner.allowsTranscoding,
                    isStopped: phase == .finished || Task.isCancelled
                ) {
                    TraceFile.write("player", "remote direct play failed (\(directError.localizedDescription)): trying server HLS")
                    engine.stop()
                    guard let hlsPlan = try? await app.planner.planTranscode(
                        item: plan.item, client: client,
                        startPosition: plan.startPosition > .zero ? plan.startPosition : nil,
                        mediaSourceId: plan.mediaSource.id, audioIndex: plan.audioStreamIndex,
                        subtitleIndex: plan.subtitleStreamIndex,
                        reason: "Remote direct play failed: \(directError.localizedDescription)"
                    ) else {
                        throw directError
                    }
                    guard phase != .finished, !Task.isCancelled else { return }
                    plan = hlsPlan
                    self.plan = hlsPlan
                    let native = app.makeEngine(.native)
                    engine = native
                    self.engine = native
                    fellBackToTranscode = true
                    recordCrashBreadcrumb(force: true)
                    TraceFile.write("player", "Plan fallback: native transcode — \(hlsPlan.url.path())")
                    try await native.load(hlsPlan, autoplay: true)
                    alreadyPlaying = true
                }
            }
            guard phase != .finished, !Task.isCancelled else {
                engine.stop()
                return
            }
            engineLoadedAt = .now
            attachPictureInPicture(engine)
            if app.isBackgrounded {
                engine.pause()
            } else if !alreadyPlaying {
                engine.play()
            }
            phase = .playing
            let ready = totalSpan.end()
            Self.log.info("Tap → playing in \(ready.milliseconds, privacy: .public) ms (mode switch overlapped)")
            TraceFile.write("player", "Tap → playing in \(Int(ready.milliseconds)) ms")
            // What the viewer sees: the press until the picture is actually
            // moving (play() returns before AVPlayer has a frame). Until then
            // the open isn't over (`isStarting`): AVPlayer's load returns at
            // once, and a slow server's wait all comes after it.
            let tapSpan = totalSpan
            Task { [weak self] in
                // Moving = the backend's clock rising (its starting value can be
                // a stream offset, e.g. MPEG-TS PTS; VLCKit reports every 100 ms).
                // The engine is read each time: AVPlayer can hand over to VLCKit.
                var engine = self?.engine
                var last = engine?.playheadNow ?? .zero
                while let self, self.isStarting, self.phase == .playing {
                    try? await Task.sleep(for: .milliseconds(10))
                    guard let current = self.engine else { return }
                    if current !== engine { engine = current; last = current.playheadNow; continue }
                    // Paused from elsewhere (lock screen, the phone): it won't move, so stop waiting.
                    if current.status == .paused { self.isStarting = false; return }
                    let now = current.playheadNow
                    defer { last = now }
                    if now > last {
                        self.isStarting = false
                        let ms = tapSpan.start.duration(to: .now).milliseconds
                        Metrics.shared.record("playback.tapToMoving", value: ms)
                        TraceFile.write("player", "Tap → moving in \(Int(ms)) ms")
                    }
                }
            }

            // Background tells the server nothing: no reporter at all.
            self.client = client
            if !isBackground {
                let reporter = PlaybackReporter(client: client, plan: plan, outbox: app.outbox)
                self.reporter = reporter
                Task { await reporter.start(position: plan.startPosition) }
            }
            updateNowPlaying()
            configureRemoteCommands()

            trickplay = TrickplayProvider(item: plan.item, mediaSourceId: plan.mediaSource.id, client: client)
            trickplay?.warm(around: plan.startPosition)
            Task { await loadDetails(client: client, plan: plan) }
            Task { await loadSidecars(client: client, plan: plan) }
            await applyInitialSubtitles(plan: plan, client: client)
            runLoop()
            watchMemory()
            recordCrashBreadcrumb(force: true)
            if app.options.seekBench { Task { await SeekBench.run(self) } }
        } catch {
            engine?.stop()
            recordCrashBreadcrumb(errorMessage: error.localizedDescription, force: true)
            guard phase != .finished, !(error is CancellationError) else { return }
            phase = .failed(error.localizedDescription)
            Self.log.error("Playback failed: \(error.localizedDescription, privacy: .public)")
            TraceFile.write("player", "Playback failed: \(error.localizedDescription)")
        }
    }

    /// Turns Background on or off mid-play. On: what's been watched so far is
    /// reported once (a resume point), then nothing more. Off: reporting
    /// starts again from here, as if this were a normal play.
    func setBackground(_ on: Bool) {
        guard on != isBackground, let engine, let plan else { return }
        isBackground = on
        let position = engine.currentTime
        TraceFile.write("player", "background \(on ? "on" : "off") at \(Int(position.seconds))s")
        if on {
            if let reporter { Task { await reporter.stop(position: position) } }
            reporter = nil
        } else if let client {
            let reporter = PlaybackReporter(client: client, plan: plan, outbox: app.outbox)
            self.reporter = reporter
            Task { await reporter.start(position: position) }
        }
    }

    /// Video never runs in the background (music and audiobooks do). If the
    /// stream is still loading, cancel it so it can't start playing while
    /// backgrounded; otherwise pause and save the resume point.
    func pauseForBackground() {
        guard phase != .finished else { return }
        if engine?.pictureInPicture?.isActive == true {
            engine?.pictureInPicture?.stop()
        }
        if phase == .preparing {
            TraceFile.write("player", "backgrounded while preparing: cancelling load")
            Task {
                await stop()
                if app.playback?.id == request.id { app.playback = nil }
            }
            return
        }
        if isPlaying {
            TraceFile.write("player", "backgrounded: pausing video")
            pause()
        }
    }

    func stop() async {
        app.nowPlaying = nil
        if app.player === self { app.player = nil }
        if app.floatingPlayer === self { app.floatingPlayer = nil }
        // Runs from end-of-item *and* from the view disappearing: once only.
        guard phase != .finished else { return }
        phase = .finished
        loop?.cancel()
        endCardTask?.cancel()
        memoryWatch?.cancel()
        if let engine { detachPictureInPicture(engine) }
        let position = engine?.currentTime ?? .zero
        engine?.stop()
        if let reporter { await reporter.stop(position: position) }
        if app.standIns == nil && !app.options.mock { CrashSessionStore.shared.clearPlayback() }
        // What was just watched (its place, watched or not) on Home, the
        // libraries and the show's page when you're back there.
        app.contentChanged()
        DisplayModeManager.reset()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        removeRemoteCommands()
        if let obs = phonePlayPause {
            NotificationCenter.default.removeObserver(obs)
            phonePlayPause = nil
        }
        thumbnailCache.removeAll()
        PerfRecorder.shared.writeIfChanged()          // TTFF/seek/decode numbers for this play
    }

    func purgeMemoryCaches() {
        thumbnailCache.removeAll()
    }

    /// 4 Hz housekeeping: subtitles, segments, reporting, end-of-item.
    private func runLoop() {
        loop = Task { [weak self] in
            var tick = 0
            var blackScreenTicks = 0
            var audioWatchdog = AudioGlitchWatchdog()
            var playbackMemoryGuard = PlaybackMemoryGuard()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let engine = self.engine else { return }
                let now = engine.currentTime
                self.subtitleText = self.subtitleTrack?.text(at: now)
                self.updateSegment(now)
                if tick % 4 == 0, let reporter = self.reporter {
                    let paused = engine.status == .paused
                    Task { await reporter.progress(position: now, paused: paused) }
                }
                if tick % 20 == 0 {
                    self.recordCrashBreadcrumb()
                }
                // General two-stage Jetsam defense for ALL active playback (not just ASS):
                // stage 1 flushes non-essential caches; stage 2 escapes VLCKit cleanly
                // to out-of-process AVPlayer HLS (or recycles VLC) before hitting the
                // tvOS/iOS per-process memory wall.
                if tick % 4 == 0, self.app.standIns == nil, !self.app.options.mock {
                    switch playbackMemoryGuard.sample(
                        engine: engine.kind,
                        isASSActive: self.drawnASS != nil,
                        isPaused: engine.status == .paused,
                        isBackgrounded: self.app.isBackgrounded
                    ) {
                    case .none:
                        break
                    case .trimCaches(let leftBytes):
                        let leftMB = leftBytes / 1_048_576
                        let foot = AvailableMemory.footprint().map { " (app \($0 / 1_048_576) MB)" } ?? ""
                        Self.log.notice("Playback memory guard: \(leftMB, privacy: .public) MB left — flushing caches")
                        TraceFile.write("memory", "playback guard: \(leftMB) MB left\(foot) at \(Int(now.seconds))s — flushing caches")
                        self.app.purgeMemoryCaches()
                        self.recordCrashBreadcrumb(force: true)
                    case .escapeVLC(let leftBytes):
                        let leftMB = leftBytes / 1_048_576
                        let foot = AvailableMemory.footprint().map { " (app \($0 / 1_048_576) MB)" } ?? ""
                        let reason = "Playback memory guard: \(leftMB) MB left\(foot) on VLCKit"
                        Self.log.notice("\(reason, privacy: .public) at \(now.seconds, privacy: .public)s")
                        TraceFile.write("memory", "\(reason) at \(Int(now.seconds))s — escaping VLCKit")
                        self.app.purgeMemoryCaches()
                        self.recordCrashBreadcrumb(force: true)
                        if let plan = self.plan, plan.method == .directPlay, !plan.url.isFileURL,
                           !self.fellBackToTranscode, self.app.planner.allowsTranscoding {
                            let handedOff = await self.handoffToNativeHLS(
                                from: engine, plan: plan, at: now, reason: reason,
                                notice: "Switched playback mode to save memory"
                            )
                            guard self.phase != .finished, !Task.isCancelled else { return }
                            if handedOff {
                                audioWatchdog.reset()
                                continue
                            }
                        }
                        guard self.phase != .finished, !Task.isCancelled, self.engine === engine else { return }
                        if engine.kind == .vlc, !self.restartedVLC {
                            self.restartedVLC = true
                            await self.switchToVLC(reason: reason, drainOldVLC: true, notice: "Refreshed player to save memory")
                            audioWatchdog.reset()
                            continue
                        }
                    }
                }
                // Runtime black-screen & audio-glitch watchdogs (remote VLC direct play):
                // if video displays 0 frames OR audio buffers drop/stall persistently,
                // seamlessly hand off at `now` to Apple's native AVPlayer HLS path.
                if tick % 4 == 0, engine.kind == .vlc, let plan = self.plan,
                   plan.method == .directPlay, !plan.url.isOnLocalNetwork,
                   !self.fellBackToTranscode, self.app.planner.allowsTranscoding {
                    let hasVideo = plan.mediaSource.videoStream != nil
                    let hasAudio = !plan.mediaSource.audioStreams.isEmpty
                    var fallbackReason: String?

                    if hasVideo, engine.status == .playing, self.inFlightSeek == nil,
                       now >= .seconds(4), engine.stats.displayedFrames == 0,
                       (engine.stats.decodedFrames > 0 || (engine.stats.bitrateMbps ?? 0) >= 0.2) {
                        blackScreenTicks += 1
                        if blackScreenTicks >= 10 {
                            blackScreenTicks = 0
                            fallbackReason = "Black-screen watchdog: 0 displayed frames on remote VLC"
                        }
                    } else if engine.stats.displayedFrames > 0 {
                        blackScreenTicks = 0
                    }

                    if fallbackReason == nil {
                        #if os(macOS)
                        let checkSilent = false
                        #else
                        let checkSilent = true
                        #endif
                        let audioAction = audioWatchdog.tick(
                            status: engine.status,
                            hasAudio: hasAudio,
                            isMuted: Silence.on,
                            currentTime: now,
                            playedAudioBuffers: engine.stats.playedAudioBuffers,
                            lostAudioBuffers: engine.stats.lostAudioBuffers,
                            decodedFrames: engine.stats.decodedFrames,
                            bitrateMbps: engine.stats.bitrateMbps ?? 0,
                            isSeeking: self.inFlightSeek != nil || engine.isSeeking,
                            allowsRemoteFallback: true,
                            checkSilentAudio: checkSilent
                        )
                        if audioAction == .fallbackToTranscode {
                            fallbackReason = "Audio-glitch watchdog: \(engine.stats.lostAudioBuffers) lost / \(engine.stats.playedAudioBuffers) played audio buffers on remote VLC"
                        }
                    }

                    if let reason = fallbackReason {
                        TraceFile.write("player", "\(reason) at \(Int(now.seconds))s — falling back to server HLS")
                        let handedOff = await self.handoffToNativeHLS(from: engine, plan: plan, at: now, reason: reason)
                        guard self.phase != .finished, !Task.isCancelled else { return }
                        if handedOff {
                            audioWatchdog.reset()
                            continue
                        }
                    }
                } else if engine.stats.displayedFrames > 0 {
                    blackScreenTicks = 0
                }
                if tick % 2 == 0, !self.request.quiet {              // for the companion app
                    self.app.player = self
                    self.app.nowPlaying = NowPlayingInfo(item: self.item, position: now.seconds,
                                                         duration: (engine.duration ?? self.item.runtime ?? .zero).seconds, paused: engine.status == .paused)
                }
                if engine.status == .ended { await self.finishedItem(); return }
                if engine.kind == .native, case .failed(let message) = engine.status {
                    if RemoteFallbackPolicy.shouldSwitchNativeFailureToVLC(fellBackToTranscode: self.fellBackToTranscode) {
                        await self.switchToVLC(reason: "AVPlayer error: \(message)")
                        continue
                    }
                    engine.stop()
                    self.phase = .failed(message)
                    return
                }
                // The server's conversion with nothing to show after 12 s on LAN
                // (20 s remotely) (a NAS that can't convert: it trickles, or sends
                // nothing, and AVPlayer waits on it for ever): the file itself
                // instead — unless we already fell back from remote direct play or
                // the user explicitly capped bitrate.
                // The playhead, not "starting": AVPlayer says it's moving before it has a frame.
                if engine.kind == .native, let plan = self.plan, plan.method == .transcode, !plan.mediaSource.isDiscImage,
                   !self.fellBackToTranscode, self.app.settings.maxBitrate == nil,
                   engine.status != .paused, engine.playheadNow < plan.startPosition + .seconds(1) {
                    let limit: Duration = plan.url.isOnLocalNetwork ? .seconds(12) : .seconds(20)
                    if (self.engineLoadedAt ?? self.openedAt).duration(to: .now) > limit {
                        await self.switchToVLC(reason: "nothing from the server's conversion in \(Int(limit.seconds)) s")
                        continue
                    }
                }
                // VLCKit stuck (a stop that never finished, an error): once, a
                // fresh player from where it was, rather than a dead screen.
                if engine.kind == .vlc, case .failed(let message) = engine.status, !self.restartedVLC {
                    self.restartedVLC = true
                    await self.switchToVLC(reason: "VLCKit: \(message)")
                    continue
                }
                if await self.applySleepTimer(engine) { return }
                tick += 1
            }
        }
    }

    func diagnosticsSummary(errorMessage: String? = nil) -> DiagnosticsReport.PlaybackSummary {
        let st = engine?.stats ?? EngineStats()
        return DiagnosticsReport.PlaybackSummary(
            engine: st.engineName.isEmpty ? (engine?.kind.rawValue ?? "none") : st.engineName,
            method: st.method.isEmpty ? (plan?.method.rawValue ?? "unknown") : st.method,
            video: st.video,
            audio: st.audio,
            decodedFrames: st.decodedFrames,
            displayedFrames: st.displayedFrames,
            droppedFrames: st.droppedFrames,
            playedAudioBuffers: st.playedAudioBuffers,
            lostAudioBuffers: st.lostAudioBuffers,
            audioRoute: AudioSessionReport.sanitizedSummary(),
            bitrateMbps: st.bitrateMbps,
            positionSeconds: Int(engine?.currentTime.seconds ?? 0),
            stalls: st.stalls,
            errorMessage: errorMessage
        )
    }

    private func recordCrashBreadcrumb(errorMessage: String? = nil, force: Bool = false) {
        guard app.standIns == nil && !app.options.mock else { return }
        CrashSessionStore.shared.recordPlayback(diagnosticsSummary(errorMessage: errorMessage), force: force)
    }

    // MARK: Segments (skip intro / credits)

    private func updateSegment(_ now: Duration) {
        let current = segments.first { $0.range.contains(now) && [.intro, .recap, .preview, .commercial, .outro].contains($0.type) }
        if current?.id != activeSegment?.id { activeSegment = current }
        if current?.type == .outro { offerEndCard(atCredits: true) }
        if let seg = current, seg.type == .intro || seg.type == .recap, app.settings.skipIntrosAutomatically, !skippedSegments.contains(seg.id) {
            skippedSegments.insert(seg.id)
            Task { await skip(seg) }
        }
    }

    func skip(_ segment: MediaSegment) async {
        skippedSegments.insert(segment.id)
        if segment.type == .outro, nextEpisode != nil, app.settings.autoplayNextEpisode {
            await finishedItem()
            return
        }
        await seek(to: .ticks(segment.endTicks))
    }

    private func loadSidecars(client: JellyfinClient, plan: PlaybackPlan) async {
        // Like the show (an episode's own Similar is thin), not the show itself.
        let show = plan.item.seriesId ?? plan.item.id
        let (segs, eps, like) = await MetadataTraffic.asBackground {
            async let segs = Self.loadSegments(client: client, item: plan.item)
            async let eps: [BaseItem]? = {
                guard plan.item.kind == .episode, let seriesId = plan.item.seriesId else { return nil }
                return try? await client.episodes(seriesId: seriesId, seasonId: nil).items
            }()
            async let like = try? client.similar(to: show, limit: 12).items
            return await (segs, eps, like)
        }
        if let eps, let idx = eps.firstIndex(where: { $0.id == plan.item.id }) {
            // Background goes round: after the last, the first again.
            if idx + 1 < eps.count { nextEpisode = eps[idx + 1] }
            followingEpisodes = Array(eps.dropFirst(idx + 1).prefix(12))
            firstEpisode = eps.first
        }
        if let like {
            similarItems = like.filter { $0.id != show && $0.seriesId != show }
        }
        segments = segs
    }

    /// Server segments (Jellyfin 10.10+ MediaSegments, filled by a provider
    /// plugin), else the Intro Skipper plugin's legacy endpoint, else
    /// chapter names. Logged so "Skip Intro never shows" is diagnosable.
    static func loadSegments(client: JellyfinClient, item: BaseItem) async -> [MediaSegment] {
        let id = item.id
        if let server = try? await client.mediaSegments(itemId: id), !server.isEmpty {
            log.info("Segments: \(server.count, privacy: .public) from MediaSegments")
            return server
        }
        if item.kind == .episode, let skipper = try? await client.introSkipperSegments(episodeId: id), !skipper.isEmpty {
            log.info("Segments: \(skipper.count, privacy: .public) from Intro Skipper")
            return skipper
        }
        let full = item.chapters == nil ? try? await client.item(id: id, fields: [.chapters]) : item
        let chapters = MediaSegment.fromChapters(full?.chapters ?? [], itemId: id, runtimeTicks: full?.runTimeTicks ?? item.runTimeTicks)
        log.info("Segments: \(chapters.count, privacy: .public) from chapter names (\(full?.chapters?.count ?? 0, privacy: .public) chapters)")
        return chapters
    }

    /// Fades audio over the timer's last seconds; at zero, stops and closes
    /// the player. True when it stopped playback.
    private func applySleepTimer(_ engine: any PlayerEngine) async -> Bool {
        let timer = app.sleepTimer
        if let volume = timer.fadeVolume {
            engine.setVolume(volume)
            sleepFading = true
        } else if sleepFading {
            engine.setVolume(1)                       // timer cancelled mid-fade
            sleepFading = false
        }
        guard timer.hasExpired else { return false }
        Self.log.info("Sleep timer: stopping playback")
        timer.reset()
        await stop()
        app.playback = nil
        return true
    }

    private func finishedItem() async {
        Self.log.info("Finished item at \(self.engine?.currentTime.seconds ?? -1, privacy: .public)s status \(String(describing: self.engine?.status), privacy: .public)")
        TraceFile.write("player", "Finished item at \(self.engine?.currentTime.seconds ?? -1)s")
        // The end card's up (from the credits): the end is Keep Going's
        // countdown running out early; with nothing to keep going to, it
        // waits for a choice.
        if let card = endCard {
            if card.next != nil, !card.held { await keepGoing() }
            return
        }
        // No credits marked: the card at the end, over the last frame.
        offerEndCard(atCredits: false)
        if endCard != nil { return }
        await advance()
    }

    // MARK: End card

    /// The end card, once per item: not in a playlist or Background (they
    /// play on by design), not floating with the screen closed, not when the
    /// sleep timer stops after this one, and only with something to offer.
    private func offerEndCard(atCredits: Bool) {
        guard !endCardOffered, phase == .playing, request.sequence.isEmpty, !isBackground, !floatFlow.screenClosed,
              app.sleepTimer.mode != .endOfItem else { return }
        let next = upNext
        let instead = somethingDifferent
        let another = nextInAnotherShow
        guard next != nil || instead != nil || another != nil else { return }
        endCardOffered = true
        endCard = EndCard(next: next, countdown: next == nil ? 0 : EndCard.seconds, another: another, instead: instead, atCredits: atCredits)
        TraceFile.write("player", "end card (\(atCredits ? "credits" : "end")): next \(next?.name ?? "none"), another \(another?.name ?? "none"), instead \(instead?.name ?? "none")")
        guard next != nil else { return }
        endCardTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Pace.of(.seconds(1)))
                guard !Task.isCancelled, let self, let card = self.endCard else { return }
                if card.countdown <= 1 { await self.keepGoing(); return }
                self.endCard?.countdown = card.countdown - 1
            }
        }
    }

    /// The remote moved while the card's up: the countdown stops and the
    /// card waits for a choice (looking at the choices isn't choosing one).
    func holdCountdown() {
        guard let card = endCard, !card.held, card.next != nil else { return }
        endCardTask?.cancel()
        endCardTask = nil
        endCard?.held = true
        TraceFile.write("player", "end card: countdown held")
    }

    /// Keep going: what's next, now.
    func keepGoing() async {
        guard endCard != nil else { return }
        dismissEndCard()
        TraceFile.write("player", "end card: keep going")
        await advance()
    }

    /// Something different: it plays instead of what was next.
    func playInstead() async {
        guard let other = endCard?.instead else { return }
        await play(other, as: "instead")
    }

    /// Next in your shows: another show's next episode, instead of what was next.
    func playAnother() async {
        guard let other = endCard?.another else { return }
        await play(other, as: "another show")
    }

    private func play(_ other: BaseItem, as choice: String) async {
        dismissEndCard()
        TraceFile.write("player", "end card: \(choice), \(other.name ?? other.id)")
        await stop()
        if app.queue.contains(item.id) { app.queue.finished(item.id) }
        app.playback = PlaybackRequest(item: other, resume: true)
    }

    /// Done for tonight: the player closes; what was next waits on Home.
    func doneForTonight() async {
        dismissEndCard()
        TraceFile.write("player", "end card: done for tonight")
        await stop()
        if app.queue.contains(item.id) { app.queue.finished(item.id) }
        app.playback = nil
    }

    /// Keep the credits: the card goes and the credits roll; at the end it
    /// plays on as it always has.
    func keepCredits() {
        dismissEndCard()
        TraceFile.write("player", "end card: keep the credits")
    }

    private func dismissEndCard() {
        endCardTask?.cancel()
        endCardTask = nil
        endCard = nil
    }

    /// After this one: the next thing (the queue, a playlist, Background,
    /// Play Next Episode), or the player closes.
    private func advance() async {
        let floated = floatFlow.screenClosed
        await stop()
        // Floating with the screen closed: it ends there. The next one would
        // open full screen over wherever you'd gone.
        if floated {
            if app.queue.contains(item.id) { app.queue.finished(item.id) }
            return
        }
        if app.sleepTimer.mode == .endOfItem {        // "End of current episode": no next one
            Self.log.info("Sleep timer: end of item")
            app.sleepTimer.reset()
            app.playback = nil
            return
        }
        // A playlist: its next item, from the start, and the rest after it.
        if let next = request.sequence.first {
            TraceFile.write("playlist", "next: \(next.name ?? next.id)")
            app.playback = PlaybackRequest(item: next, resume: false, background: isBackground, sequence: Array(request.sequence.dropFirst()))
            return
        }
        // Background: on to the next (round to the first; a film again),
        // still telling the server nothing.
        if isBackground {
            app.playback = PlaybackRequest(item: nextEpisode ?? firstEpisode ?? item, resume: false, background: true)
            return
        }
        // Queue first: the next thing in the plan, in order.
        if app.queue.contains(item.id) {
            let next = app.queue.next(after: item.id)
            app.queue.finished(item.id)
            if let next {
                TraceFile.write("queue", "next in plan: \(next.name ?? next.id)")
                app.playback = PlaybackRequest(item: next, resume: true)
                return
            }
        }
        if app.settings.autoplayNextEpisode, let next = nextEpisode {
            app.playback = PlaybackRequest(item: next, resume: true)
        } else {
            app.playback = nil
        }
    }

    // MARK: Transport

    enum PlayPauseIntent: String { case toggle, play, pause }

    /// The remote's behaviour (pause, scrub, skip, scan); every input path —
    /// presses, the touch surface, Now Playing — goes through it.
    let transport = TransportModel()
    @ObservationIgnored private var phonePlayPause: (any NSObjectProtocol)?

    /// Now Playing's commands. On an Apple TV the remote's Play/Pause button
    /// arrives only as these — as "play" or "pause", picked from what the
    /// system last heard — so a "pause" while paused is the button pressed
    /// again, not a no-op: it plays (a living-room TV ignored the second press
    /// and only Select resumed). Each is one press; the transport drops the
    /// same press arriving twice.
    func playPause(_ intent: PlayPauseIntent = .toggle, via source: String) {
        if intent != .toggle, (intent == .play) == (isPlaying && !transport.isScrubbing) {
            TraceFile.write("input", "\(source) \(intent.rawValue) while already \(isPlaying ? "playing" : "paused"): taken as the button")
        }
        transport.togglePlayPause(source: source)
    }

    private func reportState() {
        guard let engine else { return }
        if let reporter { let pos = engine.currentTime; let paused = engine.status == .paused; Task { await reporter.progress(position: pos, paused: paused, force: true) } }
        updateNowPlaying()
    }

    func togglePlayPause() { playPause(.toggle, via: "ui") }

    // MARK: Seeking

    /// Where the user has asked to be: the latest seek target while one is
    /// in flight, else the engine's position. The UI shows this, so a press
    /// moves the time instantly, and skips stack (+10 +10 +10 = +30) instead
    /// of each starting from a position that hasn't moved yet.
    var displayTime: Duration { inFlightSeek ?? engine?.currentTime ?? .zero }
    private(set) var inFlightSeek: Duration?
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var pendingSeek: Duration?
    @ObservationIgnored private var serialSeek: Task<Void, Never>?

    /// Each backend says how it wants rapid seeks fed (measured on device):
    /// VLCKit gets the latest target immediately; AVPlayer gets one seek at a
    /// time, then straight to the newest target — never a backlog either way.
    func seek(to time: Duration) async {
        guard let engine else { return }
        let target = min(max(.zero, time), engine.duration ?? time)
        inFlightSeek = target
        if engine.prefersSerialSeeks {
            pendingSeek = target
            if let running = serialSeek { await running.value; return }
            let task = Task { [weak self] in
                while let self, let next = self.pendingSeek {
                    self.pendingSeek = nil
                    await engine.seek(to: next)
                }
                self?.finishSeek(at: target, engine: engine)
                self?.serialSeek = nil
            }
            serialSeek = task
            await task.value
        } else {
            seekGeneration += 1
            let generation = seekGeneration
            await engine.seek(to: target)
            if generation == seekGeneration { finishSeek(at: target, engine: engine) }
        }
    }

    private func finishSeek(at target: Duration, engine: any PlayerEngine) {
        let landed = inFlightSeek ?? target
        inFlightSeek = nil
        trickplay?.warm(around: landed)
        if let reporter { Task { await reporter.progress(position: landed, paused: engine.status == .paused, force: true) } }
        updateNowPlaying()
    }

    func skip(by delta: Duration) async {
        await seek(to: displayTime + delta)
    }

    // MARK: Tracks

    /// Chosen here (not by the player at the start): the show remembers it
    /// for its next episode.
    func selectAudio(_ id: Int, remember: Bool = true) async {
        await engine?.selectAudio(id)
        if remember, !request.quiet, let show = plan?.item.seriesId, let stream = plan?.mediaSource.audioStreams.first(where: { $0.index == id }) {
            app.trackMemory.update(show: show) { $0.audioLanguage = stream.language }
        }
    }

    func selectSubtitle(_ index: Int?, remember: Bool = true) async {
        if remember, !request.quiet, let show = plan?.item.seriesId {
            let stream = index.flatMap { i in plan?.mediaSource.subtitleStreams.first { $0.index == i } }
            app.trackMemory.update(show: show) { $0.remember(subtitle: stream) }
        }
        selectedSubtitle = index
        foundSubtitle = nil
        subtitleTrack = nil
        subtitleText = nil
        guard let plan, let engine else { return }
        let stream = index.flatMap { i in plan.mediaSource.subtitleStreams.first { $0.index == i } }
        // AVPlayer takes text subtitles (as WebVTT from the server); ASS and
        // bitmaps hand this item to VLCKit, from where it is — unless we
        // already fell back from failed remote VLC direct play to server HLS
        // (in which case keep AVPlayer and overlay WebVTT when available).
        if engine.kind == .native, let stream, !Codecs.avPlayerSubtitles.contains((stream.codec ?? "").lowercased()) {
            if RemoteFallbackPolicy.shouldSwitchSubtitleToVLC(fellBackToTranscode: fellBackToTranscode) {
                await switchToVLC(reason: "Subtitles \(stream.codec ?? "?")")
            } else {
                if let client = app.session?.client {
                    subtitleTrack = await webVTT(of: stream, plan: plan, client: client)
                }
                return
            }
        }
        guard let engine = self.engine, let client = app.session?.client else { return }
        if plainSubtitles, let stream, MemoryGuard.covers(stream, engine: engine.kind, rendersSubtitles: engine.rendersSubtitles) {
            // Memory ran low drawing it: VLCKit lets go of the track (and
            // libass with it), and the app draws the server's WebVTT of it.
            await engine.selectSubtitle(nil, external: nil)
            subtitleTrack = await webVTT(of: stream, plan: plan, client: client)
        } else if engine.rendersSubtitles {
            // VLCKit draws them (ASS styling, PGS bitmaps). Sidecar files go
            // by URL in their own format.
            let external = stream.flatMap { s -> URL? in
                guard s.isExternal == true else { return nil }
                return app.downloads?.subtitleFile(itemId: plan.item.id, index: s.index, format: Self.fileExtension(for: s.codec))
                    ?? s.deliveryUrl.flatMap(client.absoluteURL(serverRelative:))
                    ?? client.subtitleURL(itemId: plan.item.id, mediaSourceId: plan.mediaSource.id, streamIndex: s.index, format: Self.fileExtension(for: s.codec))
            }
            await engine.selectSubtitle(stream, external: external)
        } else if let stream {
            // AVPlayer: WebVTT overlaid by the player (styled by the user's preset).
            // A download's saved copy first (no server offline).
            let url = app.downloads?.subtitleFile(itemId: plan.item.id, index: stream.index, format: "vtt")
                ?? stream.deliveryUrl.flatMap(client.absoluteURL(serverRelative:))
                ?? client.subtitleURL(itemId: plan.item.id, mediaSourceId: plan.mediaSource.id, streamIndex: stream.index, format: "vtt")
            if let (data, _) = try? await client.session.data(from: url) {
                subtitleTrack = SubtitleParser.parse(data, format: url.pathExtension)
            }
        }
    }

    static func fileExtension(for codec: String?) -> String { DownloadStore.subtitleExtension(codec) }

    /// The server's WebVTT of a stream (a download's saved copy first),
    /// its styling gone; nil when there's none to be had.
    private func webVTT(of stream: MediaStream, plan: PlaybackPlan, client: JellyfinClient) async -> SubtitleTrack? {
        let url = app.downloads?.subtitleFile(itemId: plan.item.id, index: stream.index, format: "vtt")
            ?? client.subtitleURL(itemId: plan.item.id, mediaSourceId: plan.mediaSource.id, streamIndex: stream.index, format: "vtt")
        guard let (data, response) = try? await client.session.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        let track = SubtitleParser.parse(data, format: "vtt")
        return track.cues.isEmpty ? nil : track
    }

    // MARK: Memory

    /// The item's ASS/SSA track VLCKit is drawing, if it is: what the memory
    /// guard watches. What VLCKit says it draws, not only what was asked
    /// for — it turns an MKV's default ASS on by itself, with none chosen
    /// here (subtitles set to off or forced only), and that one grew too.
    private var drawnASS: MediaStream? {
        guard !plainSubtitles, foundSubtitle == nil, let engine else { return nil }
        let index = engine.drawnSubtitleStream ?? selectedSubtitle
        let stream = subtitleOptions.first { $0.index == index }
        return MemoryGuard.covers(stream, engine: engine.kind, rendersSubtitles: engine.rendersSubtitles) ? stream : nil
    }

    /// Twice a second while VLCKit draws ASS/SSA; on low memory, once, plain
    /// subtitles for the rest of the item — playback never stops for it.
    private func watchMemory() {
        let threshold = MemoryGuard.threshold(override: app.options.memoryGuardMB)
        memoryWatch = Task { [weak self] in
            var memory = MemoryGuard(threshold: threshold)
            guard let left = await memory.watch(covered: { self.map { $0.drawnASS != nil } }), let self, let stream = self.drawnASS else { return }
            await self.memoryRanLow(drawing: stream, left: left, threshold: threshold, available: memory.available)
        }
    }

    private func memoryRanLow(drawing stream: MediaStream, left: Int, threshold: Int, available: @Sendable () -> Int?) async {
        let mb = { (bytes: Int) in bytes / 1_048_576 }
        let footprint = { AvailableMemory.footprint().map { " (the app: \(mb($0)) MB)" } ?? "" }
        let codec = stream.codec ?? "?"
        let own = stream.index != selectedSubtitle ? ", turned on by VLCKit itself" : ""
        Self.log.notice("Memory guard: \(mb(left), privacy: .public) MB left drawing \(codec, privacy: .public): plain subtitles")
        TraceFile.write("memory", "\(mb(left)) MB left\(footprint()) under \(mb(threshold)) MB, VLCKit drawing \(codec) #\(stream.index)\(own) at \(Int(displayTime.seconds))s: plain subtitles for the rest of this item")
        plainSubtitles = true
        await selectSubtitle(stream.index)
        let plain = subtitleTrack != nil
        TraceFile.write("memory", plain ? "VLCKit's track off; the server's WebVTT drawn by the app" : "VLCKit's track off; the server had no WebVTT: subtitles off")
        show(notice: plain ? "Simpler subtitles, so playback keeps going" : "Subtitles off, so playback keeps going")
        // Whether letting go of the track gave the memory back (read on the device).
        try? await Task.sleep(for: .seconds(5))
        if let after = available() { TraceFile.write("memory", "5 s later: \(mb(after)) MB left\(footprint())") }
    }

    private func show(notice words: String) {
        notice = words
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: Pace.of(.seconds(5)))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func applyInitialSubtitles(plan: PlaybackPlan, client: JellyfinClient) async {
        let streams = plan.mediaSource.mediaStreams ?? []
        let chosen: Int?
        // What you chose last time in this show, when this episode has it.
        let remembered = plan.item.seriesId.flatMap { app.trackMemory.preference(forShow: $0) }
        if request.audioIndex == nil, let audio = remembered?.audio(in: plan.mediaSource.audioStreams), audio != plan.audioStreamIndex {
            TraceFile.write("subtitles", "audio as last time in this show: \(remembered?.audioLanguage ?? "?")")
            await selectAudio(audio, remember: false)
        }
        if let explicit = request.subtitleIndex {
            chosen = explicit >= 0 ? explicit : nil            // -1 = user picked Off
        } else if let remembered, remembered.subtitlesOff {
            chosen = nil
        } else if let remembered, let index = remembered.subtitle(in: plan.mediaSource.subtitleStreams) {
            chosen = index
        } else {
            switch app.settings.subtitleMode {
            case .off: chosen = nil
            case .forcedOnly: chosen = plan.mediaSource.subtitleStreams.first { $0.isForced == true }?.index
            case .always, .serverDefault:
                chosen = SubtitleSelection.choose(from: streams, serverDefault: plan.subtitleStreamIndex, preferredLanguages: Locale.preferredLanguages)
            }
        }
        // Why subtitles are (or aren't) on, for "they didn't come on":
        // the setting, what the file has, and what was picked.
        let subs = plan.mediaSource.subtitleStreams
        let asBefore = request.subtitleIndex == nil && (remembered?.subtitlesOff == true || remembered?.subtitle(in: subs) != nil)
        let why = request.subtitleIndex != nil ? "picked before playing" : asBefore ? "as last time in this show" : "setting \(app.settings.subtitleMode.rawValue)"
        let have = subs.isEmpty ? "none" : subs.map { "\($0.index) \($0.language ?? "?") \($0.codec ?? "?")\($0.isDefault == true ? " default" : "")\($0.isForced == true ? " forced" : "")\($0.isExternal == true ? " external" : "")" }.joined(separator: ", ")
        if let chosen {
            let title = subs.first { $0.index == chosen }?.displayTitle ?? "#\(chosen)"
            Self.log.info("Subtitles on by default: \(title, privacy: .public)")
            TraceFile.write("subtitles", "\(why): on, \(title) (of \(have))")
            await selectSubtitle(chosen, remember: false)
            // VLCKit takes a moment to switch (a sidecar file later still):
            // what it says straight away is "off" either way.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                TraceFile.write("subtitles", "now: \(self.subtitleStatus)")
            }
        } else {
            TraceFile.write("subtitles", "\(why): off (of \(have))")
        }
    }

    // MARK: Scrub previews

    @ObservationIgnored private var thumbnailCache: [Int: CGImage] = [:]

    private func loadDetails(client: JellyfinClient, plan: PlaybackPlan) async {
        guard let full = await MetadataTraffic.asBackground({ try? await client.item(id: plan.item.id) }) else { return }
        details = full
        if trickplay == nil {
            trickplay = TrickplayProvider(item: full, mediaSourceId: plan.mediaSource.id, client: client)
            trickplay?.warm(around: engine?.currentTime ?? plan.startPosition)
        }
        TraceFile.write("player", trickplay.map { "trickplay \($0.width) px, every \($0.info.interval) ms" } ?? "no trickplay for this item")
    }

    /// Server trickplay when the library has it, else a frame from the
    /// backend; cached per 5 s so dragging back and forth is free.
    func scrubThumbnail(at time: Duration) async -> CGImage? {
        let bucket = Int(time.seconds / 5)
        if let hit = thumbnailCache[bucket] { return hit }
        var image = await trickplay?.thumbnail(at: time)
        if image == nil, let engine {
            var at = Duration.seconds(Double(bucket) * 5 + 2.5)
            if let end = engine.duration, end > .seconds(1) { at = min(at, end - .seconds(1)) }
            image = await engine.thumbnail(at: at)
        }
        if let image {
            thumbnailCache[bucket] = image
            if thumbnailCache.count > 400 { thumbnailCache.removeAll() }
        }
        return image
    }

    /// Text cue the player overlays (AVPlayer, or plain subtitles over
    /// VLCKit); otherwise VLCKit draws its own.
    var currentCue: String? { subtitleText }

    /// The picture's width ÷ height: what's decoding, else what the server says.
    var videoAspect: CGFloat? {
        if let f = engine?.videoFormat, f.width > 0, f.height > 0 { return CGFloat(f.width) / CGFloat(f.height) }
        if let v = plan?.mediaSource.videoStream, let w = v.width, let h = v.height, w > 0, h > 0 { return CGFloat(w) / CGFloat(h) }
        return nil
    }

    /// What's showing, as the backend reports it: the VLCKit track name, or
    /// "WebVTT" for the overlay. (Read by UI tests.)
    var subtitleStatus: String {
        guard let engine else { return "off" }
        if subtitleTrack != nil { return "WebVTT" }               // the overlay: AVPlayer's, or plain subtitles over VLCKit
        return engine.rendersSubtitles ? engine.activeSubtitleTrack ?? "off" : "off"
    }

    // MARK: Backends


    /// AVPlayer failed (to open or mid-playback), or the item needs
    /// something only VLCKit does: VLCKit takes over from the current
    /// position and keeps the item for the rest of its playback.
    /// VLCKit started again once already for this item (see the run loop).
    @ObservationIgnored private var restartedVLC = false

    /// Hands off active VLC playback cleanly to Apple's native `AVPlayer` HLS
    /// (preserving current audio/subtitle/rate/pause state, detaching PiP so
    /// tearing down VLC never ends playback, and rotating `PlaybackReporter`
    /// to the new `playSessionId`). Returns `true` if handoff took ownership.
    private func handoffToNativeHLS(
        from oldEngine: any PlayerEngine,
        plan oldPlan: PlaybackPlan,
        at position: Duration,
        reason: String,
        notice: String? = nil
    ) async -> Bool {
        guard let client else { return false }
        let activeAudio = oldEngine.selectedAudioTrack ?? oldPlan.audioStreamIndex
        let activeSub = selectedSubtitle
        guard var hlsPlan = try? await app.planner.planTranscode(
            item: oldPlan.item,
            client: client,
            startPosition: position,
            mediaSourceId: oldPlan.mediaSource.id,
            audioIndex: activeAudio,
            subtitleIndex: activeSub,
            reason: reason
        ) else { return false }
        guard phase != .finished, !Task.isCancelled, engine === oldEngine else { return true }

        let livePosition = max(oldEngine.currentTime, position)
        hlsPlan.startPosition = livePosition
        let wasPaused = oldEngine.status == .paused || app.isBackgrounded
        let previousRate = oldEngine.rate
        let preservedFoundSub = foundSubtitle

        detachPictureInPicture(oldEngine)
        if floatFlow.screenClosed { app.playback = request }
        floatFlow = PictureInPictureFlow()
        oldEngine.stop()

        if let oldReporter = reporter {
            Task { await oldReporter.stop(position: livePosition) }
            reporter = nil
        }

        AppModel.ensureVideoAudioSession()
        let native = app.makeEngine(.native)
        self.plan = hlsPlan
        self.engine = native
        self.fellBackToTranscode = true
        self.engineLoadedAt = .now
        recordCrashBreadcrumb(force: true)
        do {
            try await native.load(hlsPlan, autoplay: !wasPaused)
            guard phase != .finished, !Task.isCancelled else {
                native.stop()
                return true
            }
            if previousRate != 1 { native.setRate(previousRate) }
            attachPictureInPicture(native)
            if !isBackground {
                let nextReporter = PlaybackReporter(client: client, plan: hlsPlan, outbox: app.outbox)
                reporter = nextReporter
                Task { await nextReporter.start(position: livePosition) }
            }
            if let activeSub, hlsPlan.mediaSource.subtitleStreams.contains(where: { $0.index == activeSub }) {
                await selectSubtitle(activeSub, remember: false)
            } else if let preservedFoundSub {
                foundSubtitle = preservedFoundSub
            }
            updateNowPlaying()
            if let notice { show(notice: notice) }
            return true
        } catch {
            native.stop()
            guard phase != .finished, !Task.isCancelled else { return true }
            phase = .failed(error.localizedDescription)
            return true
        }
    }

    private func switchToVLC(reason: String, drainOldVLC: Bool = false, notice: String? = nil) async {
        guard phase != .finished, !Task.isCancelled, let old = engine, var next = plan else { return }
        let position = max(old.currentTime, old.playheadNow)
        // Paused by the person, not "not moving yet": a hand-off at the very
        // start (AVPlayer not yet playing) left VLCKit paused on frame one.
        let wasPaused = (old.status == .paused && phase == .playing && position > .seconds(1) && !transport.isScrubbing && !isPlaying) || app.isBackgrounded
        let previousRate = old.rate
        let activeAudio = old.selectedAudioTrack ?? next.audioStreamIndex
        let activeSub = selectedSubtitle
        Self.log.notice("\(old.kind == .native ? "AVPlayer" : "VLCKit", privacy: .public) → VLCKit at \(position.seconds, privacy: .public)s: \(reason, privacy: .public)")
        TraceFile.write("player", "\(old.kind == .native ? "AVPlayer" : "VLCKit") → a fresh VLCKit at \(Int(position.seconds))s: \(reason)")
        // A floating picture goes with AVPlayer: the screen back for VLCKit's.
        detachPictureInPicture(old)
        if floatFlow.screenClosed { app.playback = request }
        floatFlow = PictureInPictureFlow()
        old.stop()
        if drainOldVLC {
            await VLCEngine.drainTeardown()
            guard phase != .finished, !Task.isCancelled else { return }
        }
        next.engine = .vlc
        next.startPosition = position
        next.audioStreamIndex = activeAudio
        // It was the server's conversion that failed: the file itself, as
        // VLCKit plays it (a disc image has none to play).
        if next.method == .transcode, !next.mediaSource.isDiscImage, let client {
            next.url = client.directStreamURL(itemId: next.item.id, mediaSourceId: next.mediaSource.id, container: next.mediaSource.container, playSessionId: next.playSessionId)
            next.method = .directPlay
            next.reasons.append("Straight from the file: the server's conversion gave nothing")
        }
        next.reasons.append("Switched to VLCKit: \(reason)")
        plan = next
        let engine = app.makeEngine(.vlc)
        self.engine = engine
        self.engineLoadedAt = .now
        attachPictureInPicture(engine)
        recordCrashBreadcrumb(force: true)
        do {
            try await engine.load(next, autoplay: !wasPaused)
            guard phase != .finished, !Task.isCancelled else {
                engine.stop()
                return
            }
            if previousRate != 1 { engine.setRate(previousRate) }
            if let activeSub { await selectSubtitle(activeSub, remember: false) }
            updateNowPlaying()
            if let notice { show(notice: notice) }
        } catch {
            engine.stop()
            guard phase != .finished, !(error is CancellationError) else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Picture in Picture

    @ObservationIgnored private var floatFlow = PictureInPictureFlow()

    /// The PiP button: the picture floats and the screen closes (you can
    /// browse meanwhile); pressed while floating, it comes back.
    func togglePictureInPicture() {
        guard let pip = engine?.pictureInPicture else { return }
        if pip.isActive {
            pip.stop()
        } else {
            floatFlow.ask()
            pip.start()
        }
    }

    private func attachPictureInPicture(_ engine: any PlayerEngine) {
        guard let pip = engine.pictureInPicture else { return }
        pip.didStart = { [weak self] in self?.pictureInPictureStarted() }
        pip.restoreScreen = { [weak self] in await self?.restoreFromPictureInPicture() }
        pip.didStop = { [weak self] in self?.pictureInPictureStopped() }
    }

    private func detachPictureInPicture(_ engine: any PlayerEngine) {
        guard let pip = engine.pictureInPicture else { return }
        pip.didStart = nil
        pip.restoreScreen = nil
        pip.didStop = nil
    }

    private func pictureInPictureStarted() {
        TraceFile.write("player", "floating at \(Int(displayTime.seconds))s")
        guard floatFlow.started() == .closeScreen else { return }
        // Held by the app while the screen's closed (the screen going
        // doesn't stop playback for it: see PlayerView).
        app.floatingPlayer = self
        app.playback = nil
    }

    /// The screen again (the player view takes this controller back), and
    /// once the picture has somewhere to go, back into it.
    private func restoreFromPictureInPicture() async {
        TraceFile.write("player", "back from floating at \(Int(displayTime.seconds))s")
        guard floatFlow.restore() == .reopenScreen else { return }
        app.playback = request
        for _ in 0..<50 where engine?.videoView.window == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func pictureInPictureStopped() {
        guard floatFlow.stopped() == .endPlayback else { return }
        TraceFile.write("player", "floating window closed: playback ends")
        Task { await stop() }
    }

    // MARK: System integration

    private func updateNowPlaying() {
        guard let engine, !request.quiet else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.name ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: engine.currentTime.seconds,
            MPNowPlayingInfoPropertyPlaybackRate: engine.status == .paused ? 0.0 : Double(engine.rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let d = engine.duration { info[MPMediaItemPropertyPlaybackDuration] = d.seconds }
        if let series = item.seriesName { info[MPMediaItemPropertyAlbumTitle] = series }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        remoteTargets = [
            (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.playPause(.toggle, via: "NowPlaying") }
                return .success
            }),
            // On hardware the remote's button often arrives as these instead
            // of the toggle — unhandled, the press did nothing.
            (center.playCommand, center.playCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.playPause(.play, via: "NowPlaying") }
                return .success
            }),
            (center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.playPause(.pause, via: "NowPlaying") }
                return .success
            }),
            (center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { Task { await self?.skip(by: .seconds(10)) } }
                return .success
            }),
            (center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { Task { await self?.skip(by: .seconds(-10)) } }
                return .success
            }),
        ]
    }

    /// Every play used to add targets and never remove them.
    private func removeRemoteCommands() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets = []
    }
}
extension PlayerController: TransportTarget {
    var position: Duration { displayTime }
    var length: Duration { engine?.duration ?? item.runtime ?? .zero }
    var isPlaying: Bool { engine.map { $0.status != .paused } ?? false }

    func play() {
        guard !app.isBackgrounded else { return }
        AppModel.ensureVideoAudioSession()
        engine?.play()
        reportState()
    }

    func pause() {
        engine?.pause()
        isStarting = false                  // paused before it got going: nothing more to wait for
        reportState()
    }
}

extension PlaybackRequest {
    /// Where a resume starts — nil from the beginning — as the planner will
    /// have it (a resume point at the end starts again).
    var resumePoint: Duration? {
        resume ? PlaybackPlanner.usableStart(item.resumePosition, runtime: item.runtime) : nil
    }
}

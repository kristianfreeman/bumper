import AppCore
import AVFoundation
import DesignSystem
import Instrumentation
import JellyfinAPI
import MediaPlayer
import Observation
import PlaybackCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Plays music with no gaps between songs. It keeps playing while you browse.
///
/// The song playing and the next ones (`lookahead`) are all in one
/// AVQueuePlayer, so the next song is buffered before this one ends. One
/// runs straight into the next, as a live album or a DJ mix needs. FLAC,
/// ALAC and WAV join with no gap. AAC and MP3 lose their encoder padding
/// when the file says how much there is, which iTunes-style files do. VLC
/// plays one file at a time, so music never goes to it.
///
/// It also reports each song to Jellyfin (plays and play counts) and fills
/// in the system's Now Playing (Control Center, the remote's buttons).
@MainActor
@Observable
final class MusicPlayer {
    private(set) var queue: MusicQueue<BaseItem>
    /// Where the music came from ("Kind of Blue"), for Now Playing.
    let source: String?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = true
    private(set) var error: String?
    var current: BaseItem? { queue.current?.track }

    /// Songs kept loaded behind the one playing.
    static let lookahead = 2
    /// Seconds of the song that just began that were already buffered when
    /// it began (tests and the trace: more than none is a gapless start).
    @ObservationIgnored private(set) var bufferedAtLastChange: Double?

    @ObservationIgnored private let client: JellyfinClient
    /// Songs saved on this device play from there (and with no connection).
    @ObservationIgnored private let downloads: DownloadStore?
    @ObservationIgnored private let sleepTimer: SleepTimer
    @ObservationIgnored private let player = AVQueuePlayer()
    /// What's in the player, in order, and which queue entry each item is.
    @ObservationIgnored private var loaded: [(item: AVPlayerItem, entry: Int)] = []
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// Songs that failed in a row. A few means the server won't play any of
    /// them (signed out, offline), so the player stops rather than cycling.
    @ObservationIgnored private var failuresInARow = 0
    @ObservationIgnored private var probedFailure = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var artwork: (albumId: String, art: MPMediaItemArtwork)?
    @ObservationIgnored private var lastReport: ContinuousClock.Instant?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var lastToggle: ContinuousClock.Instant?
    /// The song Sleep Timer → End of Song started on.
    @ObservationIgnored private var sleepSong: Int?

    init(queue: MusicQueue<BaseItem>, source: String?, client: JellyfinClient, sleepTimer: SleepTimer, downloads: DownloadStore? = nil) {
        self.queue = queue
        self.source = source
        self.client = client
        self.downloads = downloads
        self.sleepTimer = sleepTimer
        player.isMuted = Silence.on
        player.actionAtItemEnd = .advance
    }

    // MARK: Transport

    func start() {
        TraceFile.write("music", "start \(current?.name ?? "?") (\(queue.entries.count) songs\(queue.isShuffled ? ", shuffled" : "")) from \(source ?? "?")")
        #if !os(macOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        observe()
        configureRemoteCommands()
        rebuild(playing: true)
        watchSleepTimer()
    }

    func togglePlayPause() {
        if let last = lastToggle, last.duration(to: .now) < .milliseconds(250) { return }   // one press, two routes
        lastToggle = .now
        isPlaying ? pause() : play()
    }

    func play() {
        if loaded.isEmpty { rebuild(playing: true); return }
        player.play()
        isPlaying = true
        report(force: true)
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        report(force: true)
        updateNowPlaying()
    }

    func seek(to time: Double) {
        let t = min(max(0, time), max(0, duration - 0.5))
        position = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
    }

    func next() {
        let playing = isPlaying || loaded.isEmpty
        guard queue.skipForward() else { return }
        if loaded.count > 1, loaded[1].entry == queue.current?.id {
            player.advanceToNextItem()                      // already loaded: the change arrives as a new current item
        } else {
            rebuild(playing: playing)
        }
    }

    /// Back to the start of the song, or (near its start) the one before.
    func previous() {
        if position > 3 || !queue.skipBack() { seek(to: 0); return }
        rebuild(playing: isPlaying || loaded.isEmpty)
    }

    /// A song from Up Next.
    func jump(to entry: Int) {
        guard queue.jump(to: entry) else { return }
        rebuild(playing: true)
    }

    var repeatMode: MusicQueue<BaseItem>.Repeat {
        get { queue.repeatMode }
        set { queue.repeatMode = newValue; topUp(); updateNowPlaying() }
    }

    var isShuffled: Bool {
        get { queue.isShuffled }
        set { queue.setShuffled(newValue); topUp(); updateNowPlaying() }
    }

    func playNext(_ songs: [BaseItem]) {
        queue.playNext(songs)
        topUp()
    }

    func add(_ songs: [BaseItem]) {
        queue.add(songs)
        topUp()
    }

    func remove(entry: Int) {
        queue.remove(id: entry)
        topUp()
    }

    func stop() {
        if let playing = loaded.first { report(force: true, stopped: true, entry: playing.entry) }
        sleepTask?.cancel()
        observations = []
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.removeAllItems()
        loaded = []
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: The player's queue

    /// Start over from the queue's current song: everything in the player
    /// goes, and the current song and the next ones go in.
    private func rebuild(playing: Bool) {
        if let leaving = loaded.first { report(force: true, stopped: true, entry: leaving.entry) }
        player.removeAllItems()
        loaded = []
        position = 0
        error = nil
        guard let entry = queue.current else { return }
        load(entry)
        topUp()
        startedSong()
        if playing { player.play() } else { player.pause() }
        isPlaying = playing
        isBuffering = playing
    }

    /// Bring what's loaded behind the current song in line with the queue:
    /// keep what's already right (it may be buffered), replace the rest.
    private func topUp() {
        guard let first = loaded.first else { return }
        guard first.entry == queue.current?.id else { rebuild(playing: isPlaying); return }
        let wanted = queue.upcoming(Self.lookahead).map(\.id)
        var keep = 1
        while keep < loaded.count, keep - 1 < wanted.count, loaded[keep].entry == wanted[keep - 1] { keep += 1 }
        for stale in loaded[keep...] { player.remove(stale.item) }
        loaded.removeSubrange(keep...)
        for id in wanted.dropFirst(keep - 1) {
            guard let entry = queue.entries.first(where: { $0.id == id }) else { continue }
            load(entry)
        }
    }

    private func load(_ entry: MusicQueue<BaseItem>.Entry) {
        // The token in a header as well as the URL: some servers refuse
        // `api_key` alone for streams (as for downloads).
        let asset = if let file = downloads?.localFile(for: entry.track.id) {
            AVURLAsset(url: file)
        } else {
            AVURLAsset(url: client.universalAudioURL(itemId: entry.track.id),
                       options: ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": client.authorizationHeader]])
        }
        let item = AVPlayerItem(asset: asset)
        guard player.canInsert(item, after: loaded.last?.item) else { return }
        player.insert(item, after: loaded.last?.item)
        loaded.append((item, entry.id))
        let name = entry.track.name ?? entry.track.id
        observations.append(item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "?"
            Task { @MainActor in self?.failed(item, name: name, message: message) }
        })
    }

    /// AVQueuePlayer moved on: the song ended (or Next, already loaded).
    private func currentItemChanged() {
        let now = player.currentItem
        guard let first = loaded.first, now !== first.item else { return }
        guard let k = loaded.firstIndex(where: { $0.item === now }) else {
            if now == nil { ended() }
            return
        }
        let ending = loaded[k - 1]
        report(stopped: true, entry: ending.entry, at: duration)
        loaded.removeFirst(k)
        let arrived = loaded[0].entry
        if queue.current?.id != arrived {
            if let after = queue.indexAfter(queue.index), queue.entries[after].id == arrived { queue.advance() } else { queue.jump(to: arrived) }
        }
        let ahead = now?.loadedTimeRanges.map(\.timeRangeValue.duration.seconds).reduce(0, +) ?? 0
        bufferedAtLastChange = ahead
        TraceFile.write("music", "into \(current?.name ?? "?") with \(String(format: "%.1f", ahead)) s already buffered")
        position = 0
        topUp()
        startedSong()
    }

    /// The last song ended: back to the first, paused, as Apple Music does.
    private func ended() {
        TraceFile.write("music", "queue finished")
        if let last = loaded.first { report(stopped: true, entry: last.entry, at: duration) }
        loaded = []
        isPlaying = false
        if let first = queue.entries.first { queue.jump(to: first.id) }
        rebuild(playing: false)
    }

    private func failed(_ item: AVPlayerItem, name: String, message: String) {
        guard loaded.contains(where: { $0.item === item }) else { return }
        let status = item.errorLog()?.events.last.map { " (HTTP \($0.errorStatusCode))" } ?? ""
        TraceFile.write("music", "\(name) failed: \(message)\(status)")
        if !probedFailure { probedFailure = true; probe(item) }
        failuresInARow += 1
        if failuresInARow >= Self.failureLimit {
            TraceFile.write("music", "\(failuresInARow) songs failed in a row; stopped")
            error = "These songs couldn't be played"
            player.removeAllItems()
            loaded = []
            isPlaying = false
            return
        }
        guard item === loaded.first?.item else {
            // A song loaded ahead: drop it now, so it can't stop the music when it's reached.
            if let i = loaded.firstIndex(where: { $0.item === item }) {
                player.remove(item)
                let entry = loaded.remove(at: i).entry
                queue.remove(id: entry)
                topUp()
            }
            return
        }
        error = "\(name) couldn't be played"
        if queue.skipForward() { rebuild(playing: true) } else { isPlaying = false }
    }

    static let failureLimit = 3

    /// What the server answers for a song that failed (status, and where a
    /// redirect points), for the trace: AVFoundation only says "failed".
    private func probe(_ item: AVPlayerItem) {
        guard let url = (item.asset as? AVURLAsset)?.url else { return }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.setValue(client.authorizationHeader, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        Task.detached {
            let delegate = NoRedirects()
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            guard let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else {
                TraceFile.write("music", "probe: no response"); return
            }
            var line = "probe: HTTP \(http.statusCode), \(http.value(forHTTPHeaderField: "Content-Type") ?? "no type")"
            if let location = http.value(forHTTPHeaderField: "Location") {
                line += ", redirects to \(location.split(separator: "?").first ?? "")"
                line += location.contains("api_key") || location.contains("ApiKey") ? " (with the token)" : " (without the token)"
            }
            TraceFile.write("music", line)
        }
    }

    private func observe() {
        observations.append(player.observe(\.currentItem) { [weak self] _, _ in
            Task { @MainActor in self?.currentItemChanged() }
        })
        // Paused from outside too (a phone call, the speakers going away).
        observations.append(player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.isPlaying = self.player.rate != 0
            }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        position = seconds
        if seconds > 0.5, player.rate != 0 { failuresInARow = 0; error = nil }
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0, abs(d - duration) > 0.5 {
            duration = d
            updateNowPlaying()
        }
        report()
    }

    private func startedSong() {
        guard let song = current else { return }
        duration = song.seconds
        report(force: true, started: true)
        loadArtwork(for: song)
        updateNowPlaying()
    }

    // MARK: Sleep timer

    private func watchSleepTimer() {
        sleepTask?.cancel()
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.checkSleepTimer()
            }
        }
    }

    private func checkSleepTimer() {
        switch sleepTimer.mode {
        case .off:
            sleepSong = nil
            player.volume = 1
        case .endOfItem:                                    // the end of this song
            if sleepSong == nil { sleepSong = queue.current?.id }
            if isPlaying, queue.current?.id != sleepSong || position >= duration - 0.6 {
                pause()
                sleepTimer.reset()
            }
        case .minutes:
            if let v = sleepTimer.fadeVolume { player.volume = v }
            if sleepTimer.hasExpired, isPlaying {
                pause()
                player.volume = 1
                sleepTimer.reset()
            }
        }
    }

    // MARK: Jellyfin

    private func report(force: Bool = false, started: Bool = false, stopped: Bool = false, entry: Int? = nil, at time: Double? = nil) {
        if !force, !started, !stopped, let last = lastReport, last.duration(to: .now) < .seconds(10) { return }
        lastReport = .now
        guard let song = (entry.flatMap { id in queue.entries.first { $0.id == id } } ?? queue.current)?.track else { return }
        let report = PlaybackProgressReport(itemId: song.id, mediaSourceId: song.id, playSessionId: nil,
                                            positionTicks: Int64(max(0, time ?? position) * Double(BaseItem.ticksPerSecond)), isPaused: !isPlaying,
                                            playMethod: "DirectPlay", audioStreamIndex: nil, subtitleStreamIndex: nil)
        let client = client
        Task {
            if started { try? await client.reportPlaybackStart(report) }
            else if stopped { try? await client.reportPlaybackStopped(report) }
            else { try? await client.reportPlaybackProgress(report) }
        }
    }

    // MARK: Now Playing

    private func updateNowPlaying() {
        guard let song = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: queue.index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.entries.count,
        ]
        if let artist = song.artistLine { info[MPMediaItemPropertyArtist] = artist }
        if let album = song.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let art = artwork, art.albumId == (song.albumId ?? song.id) { info[MPMediaItemPropertyArtwork] = art.art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        let center = MPRemoteCommandCenter.shared()
        center.changeRepeatModeCommand.currentRepeatType = switch queue.repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
        center.changeShuffleModeCommand.currentShuffleType = queue.isShuffled ? .items : .off
    }

    private func loadArtwork(for song: BaseItem) {
        let albumId = song.albumId ?? song.id
        guard artwork?.albumId != albumId, let source = ArtworkSource.resolve(song, .poster) else { return }
        let request = source.request(client: client, pixelWidth: 600)
        Task {
            guard let image = try? await ImagePipeline.shared.image(for: request) else { return }
            #if canImport(UIKit)
            artwork = (albumId, Self.artwork(UIImage(cgImage: image)))
            #else
            artwork = (albumId, Self.artwork(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))))
            #endif
            updateNowPlaying()
        }
    }

    #if canImport(UIKit)
    typealias ArtworkImage = UIImage
    #else
    typealias ArtworkImage = NSImage
    #endif

    /// MediaPlayer calls the image handler on its own queue: it can't be main-actor isolated.
    nonisolated private static func artwork(_ image: ArtworkImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { event in
                MainActor.assumeIsolated { action(event) }
                return .success
            }
            remoteTargets.append((command, target))
        }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
        on(center.togglePlayPauseCommand) { [weak self] _ in self?.togglePlayPause() }
        on(center.playCommand) { [weak self] _ in self?.play() }
        on(center.pauseCommand) { [weak self] _ in self?.pause() }
        on(center.nextTrackCommand) { [weak self] _ in self?.next() }
        on(center.previousTrackCommand) { [weak self] _ in self?.previous() }
        on(center.changePlaybackPositionCommand) { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
        }
        on(center.changeRepeatModeCommand) { [weak self] event in
            guard let e = event as? MPChangeRepeatModeCommandEvent else { return }
            self?.repeatMode = switch e.repeatType {
            case .one: .one
            case .all: .all
            default: .off
            }
        }
        on(center.changeShuffleModeCommand) { [weak self] event in
            guard let e = event as? MPChangeShuffleModeCommandEvent else { return }
            self?.isShuffled = e.shuffleType != .off
        }
    }
}

extension BaseItem {
    /// "Miles Davis", or "Miles Davis, John Coltrane": a song's artists.
    var artistLine: String? {
        if let artists, !artists.isEmpty { return artists.joined(separator: ", ") }
        return albumArtist
    }
}

/// Reports a redirect instead of following it.
private final nonisolated class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

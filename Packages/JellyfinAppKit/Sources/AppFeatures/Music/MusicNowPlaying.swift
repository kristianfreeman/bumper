import AppCore
import DesignSystem
import JellyfinAPI
import PlaybackCore
import SwiftUI

/// Now Playing: the cover, the song, where it is, the controls, and Up Next.
/// Side by side on a wide screen (the TV, a Mac window, an iPad held
/// sideways), stacked on a phone.
struct MusicNowPlayingView: View {
    let player: MusicPlayer
    @Environment(AppModel.self) private var app
    @State private var showsQueue = false
    @FocusState private var focus: Control?

    enum Control: Hashable { case previous, playPause, next, shuffle, repeatMode, queue, sleep }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height * 1.05
            ZStack {
                CoverBackdrop(player.current)
                if wide {
                    HStack(alignment: .center, spacing: Space.xxxl) {
                        cover(size: min(geo.size.height * 0.62, geo.size.width * 0.38))
                        VStack(alignment: .leading, spacing: Space.xl) {
                            titles
                            progress
                            transport(alignment: .leading)
                            options(alignment: .leading)
                        }
                        .frame(maxWidth: Size.form, alignment: .leading)
                    }
                    .padding(.horizontal, Space.xxxl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showsQueue {
                        MusicUpNext(player: player) { showsQueue = false; focus = .queue }
                            .frame(width: Size.panel)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .padding(Space.xl)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                    // Where there's no remote's Menu to go back with (a Mac window, an iPad held sideways).
                    if !Platform.isTV {
                        closeButton
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(Space.l)
                    }
                } else {
                    VStack(spacing: Space.xl) {
                        closeBar
                        if showsQueue {
                            MusicUpNext(player: player, inline: true) { showsQueue = false }
                                .frame(maxHeight: .infinity)
                        } else {
                            Spacer(minLength: 0)
                            cover(size: min(geo.size.width - 2 * Space.xl, geo.size.height * 0.45))
                            Spacer(minLength: 0)
                        }
                        titles.frame(maxWidth: .infinity, alignment: .leading)
                        progress
                        transport(alignment: .center)
                        options(alignment: .center)
                    }
                    .padding(.horizontal, Space.xl)
                    .padding(.bottom, Space.m)
                }
                status
            }
        }
        .defaultFocus($focus, .playPause)
        .tvPlayPauseCommand { player.togglePlayPause() }
        .tvExitCommand {
            if showsQueue { showsQueue = false; focus = .queue } else { app.showsMusic = false }
        }
        .animation(.spring(duration: 0.3), value: showsQueue)
    }

    private func cover(size: CGFloat) -> some View {
        CoverArt(player.current, size: size, style: .playing, paused: !player.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(player.current?.name ?? "").font(.playingTitle).foregroundStyle(VideoInk.primary).lineLimit(2)
                .accessibilityIdentifier("music.title")
            Text([player.current?.artistLine, player.current?.album].compactMap { $0 }.joined(separator: " — "))
                .font(.playingSubtitle).foregroundStyle(VideoInk.secondary).lineLimit(1)
        }
    }

    private var progress: some View {
        PlaybackProgress(position: player.position, duration: player.duration, scrubberIdentifier: "music.scrubber") { player.seek(to: $0) }
    }

    private func transport(alignment: Alignment) -> some View {
        HStack(spacing: Space.xl) {
            Pill("Previous", systemImage: "backward.fill") { player.previous() }
                .focused($focus, equals: .previous)
                .accessibilityIdentifier("music.previous")
            Pill(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill", size: .large) { player.togglePlayPause() }
                .focused($focus, equals: .playPause)
                .accessibilityIdentifier("music.playPause")
            Pill("Next", systemImage: "forward.fill") { player.next() }
                .focused($focus, equals: .next)
                .accessibilityIdentifier("music.next")
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        .tvFocusSection()
    }

    private func options(alignment: Alignment) -> some View {
        HStack(spacing: Space.m) {
            Pill("Shuffle", systemImage: "shuffle", size: .small, active: player.isShuffled) { player.isShuffled.toggle() }
                .focused($focus, equals: .shuffle)
                .accessibilityIdentifier("music.shuffle")
            Pill("Repeat", systemImage: player.repeatMode == .one ? "repeat.1" : "repeat", detail: repeatDetail, size: .small, active: player.repeatMode != .off) {
                player.repeatMode = player.repeatMode.next
            }
            .focused($focus, equals: .repeatMode)
            .accessibilityIdentifier("music.repeat")
            Menu {
                Button("Off") { app.sleepTimer.reset() }
                Button("End of Song") { app.sleepTimer.set(.endOfItem) }
                ForEach(SleepTimer.presets, id: \.self) { m in Button("\(m) Minutes") { app.sleepTimer.set(.minutes(m)) } }
            } label: {
                PillFace("Sleep Timer", detail: sleepDetail, size: .small, active: app.sleepTimer.isActive) {
                    PillSymbol(app.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz", size: .small)
                }
            }
            .buttonStyle(PillButtonStyle())
            .bareMenu()
            .focused($focus, equals: .sleep)
            Pill("Up Next", systemImage: "list.bullet", size: .small, active: showsQueue) { showsQueue.toggle() }
                .focused($focus, equals: .queue)
                .accessibilityIdentifier("music.upNext")
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        .tvFocusSection()
    }

    private var repeatDetail: String? {
        switch player.repeatMode {
        case .off: nil
        case .all: "All"
        case .one: "This song"
        }
    }

    private var sleepDetail: String? {
        switch app.sleepTimer.mode {
        case .off: nil
        case .endOfItem: "End of song"
        case .minutes: app.sleepTimer.shortLabel
        }
    }

    /// Stacked (a phone): the way out at the top (or swipe it down), and where it's playing from.
    private var closeBar: some View {
        HStack {
            closeButton
            Spacer()
            if let source = player.source {
                Text("Playing from \(source)").font(.labelText.weight(.semibold)).foregroundStyle(VideoInk.secondary).lineLimit(1)
            }
            Spacer()
            closeButton.hidden()
        }
    }

    private var closeButton: some View {
        Pill("Close", systemImage: "chevron.down", size: .small) { app.showsMusic = false }
            .accessibilityIdentifier("music.close")
    }

    /// Buffering, errors, and invisible values UI tests read.
    private var status: some View {
        VStack {
            if let error = player.error {
                Panel { Label(error, systemImage: "exclamationmark.triangle").font(.detailText).foregroundStyle(VideoInk.primary) }
            } else if player.isBuffering, player.isPlaying {
                ProgressView().padding(Space.l)
            }
            Spacer()
            HStack {
                Text(verbatim: String(Int(player.position * 1000))).accessibilityIdentifier("music.position")
                Text(verbatim: player.isPlaying ? "playing" : "paused").accessibilityIdentifier("music.state")
                Text(verbatim: String(player.queue.index)).accessibilityIdentifier("music.index")
            }
            .foregroundStyle(.clear)
            .allowsHitTesting(false)
        }
        .padding(.top, Space.xl)
    }
}

/// What plays after this song: over Now Playing on a wide screen, in place of
/// the cover on a phone (`inline`). Select one to play it now; hold one to take it out.
struct MusicUpNext: View {
    let player: MusicPlayer
    /// On a phone: in place of the cover, not over the screen.
    var inline = false
    let close: () -> Void
    @FocusState private var focused: Int?

    var body: some View {
        if inline { list } else { Panel { list } }
    }

    private var list: some View {
        let upNext = Array(player.queue.upNext)
        return VStack(alignment: .leading, spacing: Space.s) {
            ListHeading("Up Next", note: player.repeatMode == .all ? "then from the top" : nil, done: close)
            if upNext.isEmpty {
                Text(player.repeatMode == .one ? "This song, again." : "Nothing after this song.")
                    .font(.detailText).foregroundStyle(VideoInk.tertiary)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.xxs) {
                        ForEach(upNext) { entry in
                            Button { player.jump(to: entry.id) } label: {
                                KitRow(entry.track.name ?? "", subtitle: entry.track.artistLine ?? entry.track.album, lead: .artwork(entry.track, .poster), style: .overVideo) {
                                    Text(clock(entry.track.seconds))
                                }
                            }
                            .buttonStyle(BareButtonStyle())
                            .focused($focused, equals: entry.id)
                            .contextMenu {
                                Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { player.remove(entry: entry.id) }
                            }
                        }
                    }
                    .padding(.vertical, Space.xs)
                }
                .tvScrollClipDisabled()
                .environment(\.colorScheme, .dark)
            }
        }
        .tvFocusSection()
        .task { focused = upNext.first?.id }
    }
}

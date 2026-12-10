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
    @Environment(\.theme) private var theme
    @State private var showsQueue = false
    /// Dragging the bar (touch, Mac): where it's held, before it seeks.
    @State private var scrubbing: Double?
    @FocusState private var focus: Control?

    enum Control: Hashable { case previous, playPause, next, shuffle, repeatMode, queue, sleep }

    var body: some View {
        GeometryReader { geo in
            let spine = PlayerSplit.spine(in: geo)
            ZStack {
                backdrop
                if spine != nil || Self.sideBySide(geo.size) {
                    beside(geo.size, spine: spine)
                } else {
                    stacked(geo.size)
                }
                status
            }
        }
        .overlay(alignment: .top) {
            if Platform.isTouch { grabber }
        }
        .overlay(alignment: .topLeading) {
            if Platform.isMac { closeButton.padding(Space.xl) }
        }
        .modifier(PullToClose(enabled: Platform.isTouch && !showsQueue) { app.showsMusic = false })
        .presentationBackground(.clear)
        .defaultFocus($focus, .playPause)
        .tvPlayPauseCommand { player.togglePlayPause() }
        .tvExitCommand {
            if showsQueue { showsQueue = false; focus = .queue } else { app.showsMusic = false }
        }
        .animation(Motion.change, value: showsQueue)
    }

    /// Side by side: wider than tall (the TV, a Mac window, an iPad on its
    /// side), or near square and roomy (iPhone Duo open).
    static func sideBySide(_ size: CGSize) -> Bool {
        size.width > size.height * 1.05 || (size.width >= 600 && size.width >= size.height * 0.8)
    }

    /// The cover on one side, the song and its controls on the other — each
    /// on its own page either side of a fold.
    private func beside(_ size: CGSize, spine: CGRect?) -> some View {
        ZStack {
            if let spine {
                HStack(spacing: spine.width) {
                    cover(size: min(spine.minX - NowPlayingMetrics.margin * 2, size.height * 0.62))
                        .frame(width: spine.minX)
                    controls
                        .padding(.horizontal, NowPlayingMetrics.margin)
                        .frame(width: size.width - spine.maxX)
                }
                .frame(maxHeight: .infinity)
            } else {
                HStack(alignment: .center, spacing: NowPlayingMetrics.coverGap) {
                    cover(size: min(size.height * 0.62, size.width * 0.38))
                    controls.frame(maxWidth: NowPlayingMetrics.column, alignment: .leading)
                }
                .padding(.horizontal, NowPlayingMetrics.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showsQueue {
                UpNextPanel(player: player) { showsQueue = false; focus = .queue }
                    .frame(width: min(NowPlayingMetrics.panelWidth, spine.map { size.width - $0.maxX } ?? .infinity))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(NowPlayingMetrics.panelMargin)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: NowPlayingMetrics.blockGap) {
            titles(alignment: .leading)
            progress
            transport
            options
        }
    }

    /// A phone: the cover over the song and its controls (Up Next in the
    /// cover's place).
    private func stacked(_ size: CGSize) -> some View {
        VStack(spacing: Space.xl) {
            if showsQueue {
                UpNextPanel(player: player, inline: true) { showsQueue = false }
                    .frame(maxHeight: .infinity)
            } else {
                // The cover takes what the song and its controls leave, so
                // they're always on screen, however short the screen.
                GeometryReader { room in
                    cover(size: max(0, min(room.size.width, room.size.height)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .layoutPriority(-1)
            }
            titles(alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            progress
            transport
            options
        }
        .padding(.top, NowPlayingMetrics.grabberRoom)
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.m)
    }

    /// A touch screen's handle: pull it (or the whole screen) down, or tap it,
    /// to put Now Playing away.
    private var grabber: some View {
        Button { app.showsMusic = false } label: {
            Capsule().fill(.white.opacity(Dim.tertiary))
                .frame(width: NowPlayingMetrics.grabber.width, height: NowPlayingMetrics.grabber.height)
                .frame(maxWidth: .infinity, minHeight: NowPlayingMetrics.grabberRoom)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("music.close")
    }

    private var backdrop: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let song = player.current {
                Artwork(item: song, kind: .poster, width: 400)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(1.8)
                    .blur(radius: 60)
                    .saturation(1.4)
                    .opacity(Dim.secondary)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .animation(Motion.crossfade, value: song.albumId)
            }
            // Enough shade for white words; the cover's colour still shows.
            LinearGradient(colors: [.black.opacity(Dim.wash), .black.opacity(Dim.tertiary)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
    }

    private func cover(size: CGFloat) -> some View {
        NowPlayingCover(player.current, size: size, playing: player.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private func titles(alignment: HorizontalAlignment) -> some View {
        NowPlayingTitles(player.current?.name ?? "", byline: player.current?.artistLine, source: player.current?.album,
                         alignment: alignment, identifier: "music.title")
    }

    private var progress: some View {
        let length = max(1, player.duration)
        let at = scrubbing ?? player.position
        return VStack(alignment: .leading, spacing: Space.s) {
            if Platform.isTV {
                ProgressTrack(at / length)
            } else {
                #if !os(tvOS)
                Slider(value: Binding(get: { at }, set: { scrubbing = $0 }), in: 0...length) { editing in
                    if !editing, let t = scrubbing { player.seek(to: t); scrubbing = nil }
                }
                .tint(.white)
                .accessibilityIdentifier("music.scrubber")
                #endif
            }
            HStack {
                Text(clock(at))
                Spacer()
                Text("−" + clock((length - at).rounded(.up)))
            }
            .font(.smallText.monospacedDigit())
            .foregroundStyle(.white.opacity(Dim.secondary))
        }
    }

    private var transport: some View {
        HStack(spacing: NowPlayingMetrics.transportGap) {
            TransportButton("Previous", systemImage: "backward.fill") { player.previous() }
                .focused($focus, equals: .previous)
                .accessibilityIdentifier("music.previous")
            TransportButton(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlayPause() }
                .focused($focus, equals: .playPause)
                .accessibilityIdentifier("music.playPause")
            TransportButton("Next", systemImage: "forward.fill") { player.next() }
                .focused($focus, equals: .next)
                .accessibilityIdentifier("music.next")
        }
        .frame(maxWidth: .infinity, alignment: Platform.isTV ? .leading : .center)
        .tvFocusSection()
    }

    private var options: some View {
        HStack(spacing: NowPlayingMetrics.optionGap) {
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
        .frame(maxWidth: .infinity, alignment: Platform.isTV ? .leading : .center)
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

    private var closeButton: some View {
        Button { app.showsMusic = false } label: {
            Image(systemName: "chevron.down").font(.symbol.weight(.semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("music.closeButton")
    }

    /// Buffering, errors, and invisible values UI tests read.
    private var status: some View {
        VStack {
            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.detailText).padding(Space.l).overVideoPanel(cornerRadius: Radius.medium)
            } else if player.isBuffering, player.isPlaying {
                ProgressView().padding(Space.l)      // ui-lint: allow state — buffering over Now Playing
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
        .padding(.top, Space.xxxl)
    }
}

/// Pull it down to put it away (a touch screen; the buttons, the bar and
/// Up Next's list keep their own drags). It follows the finger.
private struct PullToClose: ViewModifier {
    let enabled: Bool
    let close: () -> Void
    @State private var pulled: CGFloat = 0

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        content
            .offset(y: pulled)
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { drag in
                        guard drag.translation.height > abs(drag.translation.width) || pulled > 0 else { return }
                        pulled = max(0, drag.translation.height)
                    }
                    .onEnded { drag in
                        if pulled > 0, drag.translation.height > 140 || drag.predictedEndTranslation.height > 400 {
                            close()
                        } else {
                            withAnimation(Motion.change) { pulled = 0 }
                        }
                    },
                including: enabled ? .all : .subviews)
        #endif
    }
}

/// What plays after this song. Select one to play it now; hold one to take it out.
struct UpNextPanel: View {
    let player: MusicPlayer
    /// On a phone: in place of the cover, not over the screen.
    var inline = false
    let close: () -> Void
    @FocusState private var focused: Int?

    var body: some View {
        let upNext = Array(player.queue.upNext)
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                Text("Up Next").font(.lineTitle).foregroundStyle(.white)
                if player.repeatMode == .all { Text("then from the top").font(.smallText).foregroundStyle(.white.opacity(Dim.secondary)) }
                Spacer()
                if !Platform.isTV {
                    Button("Done", action: close).buttonStyle(.borderless).foregroundStyle(.white)
                }
            }
            .padding(.horizontal, NowPlayingMetrics.panelInset)
            if upNext.isEmpty {
                Text(player.repeatMode == .one ? "This song, again." : "Nothing after this song.")
                    .font(.detailText).foregroundStyle(.white.opacity(Dim.secondary)).padding(.horizontal, NowPlayingMetrics.panelInset)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LineList(upNext, single: true) { entry in
                        Line(entry.track.name ?? "", subtitle: entry.track.artistLine ?? " ", leading: .picture(entry.track, round: false),
                             opens: false, detail: clock(entry.track.seconds)) { player.jump(to: entry.id) }
                            .focused($focused, equals: entry.id)
                            .contextMenu {
                                Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { player.remove(entry: entry.id) }
                            }
                    }
                    .padding(.vertical, Space.s)
                }
                .tvScrollClipDisabled()
                .environment(\.colorScheme, .dark)
            }
        }
        .padding(inline ? 0 : NowPlayingMetrics.panelPadding)
        .modifier(PanelBackground(inline: inline))
        .tvFocusSection()
        .task { focused = upNext.first?.id }
    }
}

private struct PanelBackground: ViewModifier {
    let inline: Bool
    func body(content: Content) -> some View {
        if inline { content } else { content.overVideoPanel(cornerRadius: Radius.large) }
    }
}


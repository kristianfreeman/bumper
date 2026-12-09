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
            let wide = geo.size.width > geo.size.height * 1.05
            ZStack {
                backdrop
                if wide {
                    HStack(alignment: .center, spacing: Platform.isTV ? 90 : 48) {
                        cover(size: min(geo.size.height * 0.62, geo.size.width * 0.38))
                        VStack(alignment: .leading, spacing: Platform.isTV ? 40 : 24) {
                            titles(alignment: .leading)
                            progress
                            transport
                            options
                        }
                        .frame(maxWidth: Platform.isTV ? 900 : 560, alignment: .leading)
                    }
                    .padding(.horizontal, Platform.isTV ? 100 : 48)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showsQueue {
                        UpNextPanel(player: player) { showsQueue = false; focus = .queue }
                            .frame(width: Platform.isTV ? 760 : 380)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .padding(Platform.isTV ? 60 : 20)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                } else {
                    VStack(spacing: 22) {
                        closeBar
                        if showsQueue {
                            UpNextPanel(player: player, inline: true) { showsQueue = false }
                                .frame(maxHeight: .infinity)
                        } else {
                            Spacer(minLength: 0)
                            cover(size: min(geo.size.width - 48, geo.size.height * 0.45))
                            Spacer(minLength: 0)
                        }
                        titles(alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                        progress
                        transport
                        options
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                }
                status
            }
        }
        .defaultFocus($focus, .playPause)
        .tvPlayPauseCommand { player.togglePlayPause() }
        .tvExitCommand {
            if showsQueue { showsQueue = false; focus = .queue } else { app.showsMusic = false }
        }
        .overlay(alignment: .topLeading) {
            if Platform.isMac { closeButton.padding(20) }
        }
        .animation(.spring(duration: 0.3), value: showsQueue)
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
                    .opacity(0.85)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.8), value: song.albumId)
            }
            // Enough shade for white words; the cover's colour still shows.
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
    }

    private func cover(size: CGFloat) -> some View {
        Group {
            if let song = player.current {
                Artwork(item: song, kind: .poster, width: size)
            } else {
                Color.white.opacity(0.08)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: Platform.isTV ? 24 : 14))
        .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
        .scaleEffect(player.isPlaying ? 1 : 0.9)
        .animation(.spring(duration: 0.45), value: player.isPlaying)
        .frame(maxWidth: .infinity)
    }

    private func titles(alignment: HorizontalAlignment) -> some View {
        // The song, then who it's by, then the album: each on its own line,
        // so a long album name never cuts the artist off.
        VStack(alignment: alignment, spacing: Platform.isTV ? 8 : 4) {
            Text(player.current?.name ?? "").font(Platform.isTV ? .title3.bold() : .title3.bold()).foregroundStyle(.white)
                .lineLimit(2).minimumScaleFactor(0.8)
                .accessibilityIdentifier("music.title")
            if let by = player.current?.artistLine {
                Text(by).font(Platform.isTV ? .headline : .body).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }
            if let album = player.current?.album {
                Text(album).font(Platform.isTV ? .callout : .subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
        }
    }

    private var progress: some View {
        let length = max(1, player.duration)
        let at = scrubbing ?? player.position
        return VStack(alignment: .leading, spacing: 8) {
            if Platform.isTV {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(.white).frame(width: max(8, geo.size.width * min(1, at / length)))
                    }
                }
                .frame(height: 8)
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
            .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var transport: some View {
        HStack(spacing: Platform.isTV ? 30 : 28) {
            TransportDisc("Previous", systemImage: "backward.fill") { player.previous() }
                .focused($focus, equals: .previous)
                .accessibilityIdentifier("music.previous")
            TransportDisc(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlayPause() }
                .focused($focus, equals: .playPause)
                .accessibilityIdentifier("music.playPause")
            TransportDisc("Next", systemImage: "forward.fill") { player.next() }
                .focused($focus, equals: .next)
                .accessibilityIdentifier("music.next")
        }
        .frame(maxWidth: .infinity, alignment: Platform.isTV ? .leading : .center)
        .tvFocusSection()
    }

    private var options: some View {
        HStack(spacing: Platform.isTV ? 22 : 18) {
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

    /// A phone's way out: the bar at the top (or swipe it down).
    private var closeBar: some View {
        HStack {
            closeButton
            Spacer()
            if let source = player.source {
                Text("Playing from \(source)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .opacity(Platform.isTV || Platform.isMac ? 0 : 1)
    }

    private var closeButton: some View {
        Button { app.showsMusic = false } label: {
            Image(systemName: "chevron.down").font(.title3.weight(.semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("music.close")
    }

    /// Buffering, errors, and invisible values UI tests read.
    private var status: some View {
        VStack {
            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.detailText).padding(16).overVideoPanel(cornerRadius: 16)
            } else if player.isBuffering, player.isPlaying {
                ProgressView().padding(16)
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
        .padding(.top, 40)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Up Next").font(.headline).foregroundStyle(.white)
                if player.repeatMode == .all { Text("then from the top").font(.smallText).foregroundStyle(.white.opacity(0.6)) }
                Spacer()
                if !Platform.isTV {
                    Button("Done", action: close).buttonStyle(.borderless).foregroundStyle(.white)
                }
            }
            .padding(.horizontal, Platform.isTV ? 20 : 4)
            if upNext.isEmpty {
                Text(player.repeatMode == .one ? "This song, again." : "Nothing after this song.")
                    .font(.detailText).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, Platform.isTV ? 20 : 4)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Platform.isTV ? 6 : 0) {
                        ForEach(upNext) { entry in
                            Button { player.jump(to: entry.id) } label: {
                                SongRow(song: entry.track, numbered: false, albumArtist: nil, playing: false)
                            }
                            .buttonStyle(BareButtonStyle())
                            .focused($focused, equals: entry.id)
                            .contextMenu {
                                Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { player.remove(entry: entry.id) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .tvScrollClipDisabled()
                .environment(\.colorScheme, .dark)
            }
        }
        .padding(inline ? 0 : (Platform.isTV ? 30 : 16))
        .modifier(PanelBackground(inline: inline))
        .tvFocusSection()
        .task { focused = upNext.first?.id }
    }
}

private struct PanelBackground: ViewModifier {
    let inline: Bool
    func body(content: Content) -> some View {
        if inline { content } else { content.overVideoPanel(cornerRadius: Platform.isTV ? 32 : 18) }
    }
}

/// Previous, Play/Pause and Next: three round buttons of one size, a symbol
/// each (the name is for VoiceOver). On the TV a focused one turns white.
struct TransportDisc: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(DiscStyle())
        .accessibilityLabel(title)
    }

    private struct DiscStyle: ButtonStyle {
        @Environment(\.isFocused) private var focused
        static let size: CGFloat = Platform.isTV ? 96 : 64

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: Self.size * 0.36, weight: .semibold))
                .foregroundStyle(focused ? Color.black : Color.white)
                .frame(width: Self.size, height: Self.size)
                .background(Circle().fill(focused ? Color.white : Color.white.opacity(Platform.isTV ? 0.14 : 0.12)))
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : focused ? 1.1 : 1)
                .animation(.smooth(duration: 0.2), value: focused)
                .animation(.smooth(duration: 0.12), value: configuration.isPressed)
        }
    }
}

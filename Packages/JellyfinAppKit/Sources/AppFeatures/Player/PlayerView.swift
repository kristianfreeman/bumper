import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import os
import PlaybackCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Full-screen player — one UI for both backends. The remote's behaviour
/// lives in `TransportModel` (see its table); this view draws it and routes
/// the remote to it through `RemoteGestures`.
struct PlayerView: View {
    let request: PlaybackRequest
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var controller: PlayerController?
    @State private var chromeVisible = true
    /// Up's Audio & Subtitles or Down's More (the TV).
    @State private var openPanel: CompassPanel?
    @State private var scrubThumb: CGImage?
    @State private var flash: Flash?
    @State private var hideTask: Task<Void, Never>?
    @State private var thumbTask: Task<Void, Never>?
    /// Pinched out: the picture fills the screen (iPhone, iPad).
    @State private var fills = false
    /// Off the TV: the Find Subtitles and More sheets.
    @State private var findingSubtitles = false
    @State private var showsMore = false
    /// The picture full screen (false) or over the controls (true) by
    /// choice; nil goes by the space's shape. A new shape clears it.
    @State private var splitChoice: Bool?
    /// Split: Find Subtitles opens below the picture, not in a sheet.
    @State private var docked = false
    /// The space can take a split (no split button on a phone on its side).
    @State private var canSplit = false
    /// The split here is side by side (an iPad on its side, a wide Mac window).
    @State private var splitsBeside = false
    @State private var diagnosticsNote: String?
    @FocusState private var focus: PlayerFocus?

    enum PlayerFocus: Hashable { case surface, skip, tab(MoreTab), option(String) }

    var body: some View {
        // Two halves for the type checker (one long chain was too much on
        // macOS). Called on self: a modifier holding a copy of the view saw
        // copies of its state, and playback never started.
        lifecycle(layers)
    }

    @ViewBuilder
    private var layers: some View {
        #if os(tvOS)
        layers(PlayerSplit.full)
        #else
        // Room for more than the picture (a phone or iPad upright, a tall Mac
        // window, iPhone Duo folded on a table): the picture on top, the
        // controls and what's around it below. One tree either way, so the
        // video view is never rehosted.
        GeometryReader { proxy in
            let byShape = PlayerSplit.splits(proxy.size, fold: PlayerSplit.fold(in: proxy))
            let allowed = PlayerSplit.canSplit(proxy.size, fold: PlayerSplit.fold(in: proxy))
            let layout = allowed && (splitChoice ?? byShape)
                ? PlayerSplit(size: proxy.size, fold: PlayerSplit.fold(in: proxy), aspect: controller?.videoAspect)
                : PlayerSplit.full
            layers(layout)
                .onChange(of: byShape) { _, _ in splitChoice = nil }      // a new shape: its own way again
                .onChange(of: layout.isSplit, initial: true) { _, split in docked = split }
                .onChange(of: allowed, initial: true) { _, can in canSplit = can }
                .onChange(of: PlayerSplit.sideBySide(proxy.size, fold: PlayerSplit.fold(in: proxy)), initial: true) { _, beside in splitsBeside = beside }
        }
        #endif
    }

    private func layers(_ split: PlayerSplit) -> some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let engine = controller?.engine {
                VideoSurface(view: engine.videoView)
                    .modifier(split.picture)
                if engine.pictureInPicture?.isActive == true {
                    // Floating, with the screen still here (you left the app and came back).
                    VStack(spacing: Space.m) {
                        Image(systemName: "pip").font(.symbolLarge.weight(.light))
                        Text("Playing in Picture in Picture").font(.symbolSmall)
                    }
                    .foregroundStyle(.white.opacity(Dim.secondary))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .modifier(split.picture)
                }
            }
            if let controller {
                SubtitleOverlay(cue: controller.currentCue, scale: app.settings.subtitleScale, style: app.settings.subtitleStyle, font: app.settings.subtitleFont,
                                raised: chromeVisible && !split.isSplit, videoAspect: controller.videoAspect, fullBleed: !split.isSplit)
                    .modifier(split.picture)
                Text(controller.subtitleStatus)                 // invisible; UI tests read it
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier("player.subtitles")
                    .allowsHitTesting(false)
                // Position and scrub head in ms, for UI tests (invisible).
                Text(verbatim: String(Int(controller.displayTime.milliseconds)))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier("player.time")
                    .allowsHitTesting(false)
                Text(verbatim: controller.transport.head.map { String(Int($0.milliseconds)) } ?? "none")
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier("player.head")
                    .allowsHitTesting(false)
            }
            ChromeScrim()
                .opacity(chromeVisible || openPanel != nil ? 1 : 0)
                .modifier(split.picture)
            // The video's focus target (a sibling of the panels, so left/right
            // in a panel move focus, not the video). Presses and swipes on it
            // are read by RemoteGestures. Disable when a failure EmptyState is
            // showing so Siri Remote focus lands on Close / Send Diagnostics.
            let hasFailure: Bool = {
                if case .failed? = controller?.phase { return true }
                return false
            }()
            Color.clear
                .contentShape(.rect)
                .focusable(openPanel == nil && !hasFailure)
                .focused($focus, equals: .surface)
                .modifier(split.picture)
                .accessibilityIdentifier("player.surface")
                #if !os(tvOS)
                // Tap / click the picture: the controls (or a menu) come and go.
                .onTapGesture {
                    if openPanel != nil { closePanel() } else if chromeVisible { chromeVisible = false } else { showChrome() }
                }
                // Pinch out to fill the screen, in to see the whole picture.
                .simultaneousGesture(MagnifyGesture().onEnded { value in
                    if value.magnification > 1.08 { fills = true } else if value.magnification < 0.92 { fills = false }
                })
                #endif
            if let controller {
                RemoteGestures(transport: controller.transport, active: focus == .surface && openPanel == nil && !hasFailure,
                               // Select with the controls down brings them up (playing on);
                               // with them up, it plays and pauses.
                               showsControls: { if chromeVisible { return false }; showChrome(); return true },
                               // Right while an intro plays skips it (the Right edge says so).
                               skipsSegment: {
                                   guard let segment = controller.activeSegment, controller.endCard == nil else { return false }
                                   Task { await controller.skip(segment) }
                                   showChrome()
                                   return true
                               }) { up in
                    // The first press shows the controls (and what Up and
                    // Down do); the next opens Audio & Subtitles or More.
                    if chromeVisible { open(up ? .languages : .more) } else { showChrome() }
                }
                .frame(width: 0, height: 0)
            }
            preparingOverlay
                .modifier(split.picture)                // split: loading in the picture, the controls already below
            #if os(tvOS)
            // The edges and the timeline while the controls are up (a panel
            // has the screen to itself); an intro's Skip on the right even
            // when they're not.
            let segment = controller?.endCard == nil ? controller?.activeSegment.map(label(for:)) : nil
            if let controller, let engine = controller.engine, openPanel == nil, chromeVisible || segment != nil {
                CompassChrome(controller: controller, engine: engine, scrubTime: controller.transport.head, scrubThumb: scrubThumb,
                              full: chromeVisible, segment: segment)
                    .transition(.opacity)
            }
            #else
            if split.isSplit, let controller, let engine = controller.engine {
                // On the picture, as full screen: play, skip and the timeline,
                // tapped up and fading on their own.
                if chromeVisible {
                    TouchControls(controller: controller, engine: engine, close: { leavePlayer() }, poke: { showChrome() },
                                  findingSubtitles: $findingSubtitles, showsMore: $showsMore, style: .overPicture,
                                  split: { splitChoice = false })
                        .modifier(split.pictureArea)
                        .transition(.opacity)
                }
                // Below the picture (and the fold), or beside it: the menus
                // and what's around it, always up.
                PlayerPanel(controller: controller, engine: engine, close: { leavePlayer() }, poke: { showChrome() },
                            fullScreen: { splitChoice = false }, findingSubtitles: $findingSubtitles, sideBySide: split.isSideBySide)
                    .padding(.top, split.panelTop)
                    .padding(.leading, split.pictureWidth ?? 0)
                if let width = split.pictureWidth, let height = split.pictureHeight {
                    // Side by side: what it is, under the picture.
                    WatchHeader(controller: controller)
                        .padding(.horizontal, Space.xxl)
                        .padding(.top, Space.l)
                        .frame(width: width, alignment: .topLeading)
                        .padding(.top, height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .foregroundStyle(.white)
                }
            } else if chromeVisible, let controller, let engine = controller.engine {
                TouchControls(controller: controller, engine: engine, close: { leavePlayer() }, poke: { showChrome() },
                              findingSubtitles: $findingSubtitles, showsMore: $showsMore,
                              split: canSplit ? { splitChoice = true } : nil, splitsBeside: splitsBeside)
                    .transition(.opacity)
            }
            #endif
            if let controller {
                switch openPanel {
                case .languages:
                    LanguagesCard(controller: controller, focus: $focus, close: { closePanel() })
                        .transition(.opacity.combined(with: .move(edge: .top)))
                case .more:
                    MorePanel(controller: controller, focus: $focus, close: { closePanel() })
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                case nil:
                    EmptyView()
                }
            }
            FlashView(flash: flash)
                .modifier(split.pictureArea)
            PlayerNotice(words: controller?.notice)
                .modifier(split.pictureArea)
            #if !os(tvOS)
            skipButton(docked: split.isSplit)               // the TV's is the Right edge
                .modifier(split.pictureArea)
            #endif
            if let controller, let card = controller.endCard {
                EndCardView(card: card, controller: controller, focus: $focus)
                    .transition(.opacity)
            }
            if app.showsPerformanceHUD, let engine = controller?.engine {
                EngineStatsView(stats: engine.stats, format: engine.videoFormat)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(Space.xxxl)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The player's modifiers, apart from its layers (one long chain was
    /// too much for the type checker on macOS).
    private func lifecycle<V: View>(_ content: V) -> some View {
        content
            .defaultFocus($focus, .surface)
            .tvExitCommand(perform: handleExit)
            #if !os(tvOS)
            // A keyboard (Mac, iPad): Space plays and pauses, arrows skip, Escape leaves.
            .focusable()
            .onKeyPress(.space) { controller?.togglePlayPause(); showChrome(); return .handled }
            .onKeyPress(.leftArrow) { Task { await controller?.skip(by: .seconds(-10)) }; showChrome(); return .handled }
            .onKeyPress(.rightArrow) { Task { await controller?.skip(by: .seconds(10)) }; showChrome(); return .handled }
            // As Down on the remote: the controls first, then More.
            .onKeyPress(.downArrow) { if chromeVisible { showsMore = true } else { showChrome() }; return .handled }
            .onKeyPress(.escape) { handleExit(); return .handled }
            #endif
            .animation(Motion.change, value: chromeVisible)
            .animation(Motion.change, value: openPanel)
            .animation(Motion.change, value: controller?.endCard == nil)
            .task {
                // Back from Picture in Picture: the same playback, where it is.
                if let floating = app.floatingPlayer {
                    app.floatingPlayer = nil
                    if floating.request.id == request.id {
                        controller = floating
                        floating.transport.onActivity = { showChrome() }
                        scheduleHide()
                        return
                    }
                    await floating.stop()                  // something else to play: the floating one ends
                }
                let c = PlayerController(request: request, app: app)
                controller = c
                c.transport.onActivity = { showChrome() }
                await c.start()
                scheduleHide()
            }
            .onDisappear {
                // Closed for Picture in Picture: it plays on, held by the app.
                if let controller, app.floatingPlayer !== controller { Task { await controller.stop() } }
            }
            .onChange(of: fills) { _, fill in controller?.engine?.setFillsScreen(fill) }
            // A new engine (AVPlayer handing over to VLCKit) keeps the choice.
            .onChange(of: controller?.engine.map { ObjectIdentifier($0) }) { _, _ in controller?.engine?.setFillsScreen(fills) }
            #if !os(tvOS)
            .onChange(of: controller?.activeSegment?.id) { _, id in
                if id != nil { focus = .skip } else if focus == .skip { focus = .surface }
            }
            #endif
            .onChange(of: focus) { _, now in
                TraceFile.write("focus", now.map { "\($0)" } ?? "none")
                scheduleHide()                               // every move is activity
            }
            // The end card: the controls and any open panel make way for it.
            .onChange(of: controller?.endCard == nil) { _, gone in
                if !gone { openPanel = nil; chromeVisible = false } else { showChrome() }
            }
            .onChange(of: controller?.transport.head) { _, head in updateThumbnail(for: head) }
            .onChange(of: controller?.transport.feedback) { _, feedback in
                guard let feedback else { return }
                show(Flash(feedback.kind))
            }
            .task(id: controller?.transport.scanning != nil) {
                // A held left/right: advance the head every frame.
                guard let transport = controller?.transport, transport.scanning != nil else { return }
                var last = ContinuousClock.now
                while !Task.isCancelled, transport.scanning != nil {
                    try? await Task.sleep(for: .milliseconds(16))
                    let now = ContinuousClock.now
                    transport.tick(last.duration(to: now))
                    last = now
                }
            }
            .hidesSystemOverlays()
            #if !os(tvOS)
            .sheet(isPresented: Binding(get: { findingSubtitles && !docked }, set: { findingSubtitles = $0 }),
                   onDismiss: { if !docked { controller?.subtitleSearch = .idle; showChrome() } }) {
                if let controller { FindSubtitlesSheet(controller: controller) { findingSubtitles = false } }
            }
            .sheet(isPresented: $showsMore, onDismiss: { showChrome() }) {
                if let controller { MoreSheet(controller: controller) }
            }
            #endif
    }

    /// Back onto the video once a panel's gone: it becomes focusable again first.
    private func focusVideo() {
        Task { @MainActor in
            for _ in 0..<5 where focus != .surface {
                await Task.yield()
                focus = .surface
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private var preparingOverlay: some View {
        // Up until the picture moves, not just until it's opened: AVPlayer
        // says it's playing at once, and a slow server's wait came after,
        // over a black screen. One branch for both, so the note's second
        // counts from the start.
        let phase = controller?.phase
        if phase == nil || phase == .preparing || phase == .playing && controller?.isStarting == true {
            ZStack {
                FocusBackdrop(request.item)
                VStack(spacing: Space.xxl) {
                    ProgressView().scaleEffect(1.6)
                    VStack(spacing: Space.s) {
                        Text(request.item.name ?? "").font(.sectionTitle).foregroundStyle(theme.primaryText)
                        SlowStartNote(resumingAt: request.resumePoint)
                    }
                }
            }
            .allowsHitTesting(false)                 // a tap still brings up the controls
            .transition(.opacity)
        } else if case .failed(let message) = phase {
            EmptyState("Can’t Play This", symbol: "exclamationmark.triangle", message: diagnosticsNote.map { "\(message)\n\n\($0)" } ?? message) {
                Pill("Close", systemImage: "xmark", prominent: true, alwaysShowsTitle: true) {
                    app.playback = nil
                }
                .accessibilityIdentifier("player.error.close")
                Pill("Send Diagnostics", systemImage: "stethoscope", alwaysShowsTitle: true) {
                    Task {
                        do {
                            let code = try await app.sendDiagnostics(playbackError: message)
                            diagnosticsNote = "Diagnostics sent (code \(code))."
                        } catch {
                            diagnosticsNote = error.localizedDescription
                        }
                    }
                }
                .accessibilityIdentifier("player.error.diagnostics")
            }
            .environment(\.theme, .bumper)
        }
    }

    @ViewBuilder
    private func skipButton(docked: Bool) -> some View {
        if let controller, let segment = controller.activeSegment, controller.endCard == nil {
            Button {
                Task { await controller.skip(segment) }
            } label: {
                Label(label(for: segment), systemImage: "forward.end.fill").font(.lineTitle).padding(.horizontal, Space.m)
            }
            .focused($focus, equals: .skip)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.horizontal, TouchMetrics.skipInset)
            .padding(.bottom, chromeVisible ? (docked && !Platform.isTV ? Space.huge : TouchMetrics.skipRaised) : TouchMetrics.skipRest)
            .transition(.opacity)
        }
    }

    private func label(for segment: MediaSegment) -> String {
        switch segment.type {
        case .intro: "Skip Intro"
        case .recap: "Skip Recap"
        case .preview: "Skip Preview"
        case .commercial: "Skip Ad"
        case .outro: controller?.nextEpisode != nil ? "Next Episode" : "Skip Credits"
        case .unknown: "Skip"
        }
    }

    // MARK: Input

    /// Up or Down from the video: Audio & Subtitles, or More (not mid-scrub,
    /// nor over the end card).
    private func open(_ panel: CompassPanel) {
        guard controller?.transport.isScrubbing != true, controller?.endCard == nil else { return }
        openPanel = panel
        chromeVisible = true
        scheduleHide()
    }

    private func closePanel() {
        openPanel = nil
        focusVideo()
        showChrome()
    }

    /// Menu/Back: close a panel → cancel a scrub → hide the controls → leave
    /// the player.
    private func handleExit() {
        // The end card: over the credits, Menu lets them roll; at the end, it leaves.
        if let card = controller?.endCard {
            if card.atCredits { controller?.keepCredits(); focus = .surface } else { Task { await controller?.doneForTonight() } }
            return
        }
        // Found subtitles → back to the list (not out of the card).
        if openPanel == .languages, let controller, controller.subtitleSearch != .idle { controller.subtitleSearch = .idle; return }
        if openPanel != nil { closePanel(); return }
        if controller?.transport.cancel() == true { showChrome(); return }
        if chromeVisible && controller?.isPlaying == true { chromeVisible = false; return }
        leavePlayer()
    }

    private func leavePlayer() {
        Task {
            await controller?.stop()
            app.playback = nil
        }
    }

    /// The thumbnail for the scrub head; a newer position supersedes it (the
    /// last image stays up meanwhile, so dragging never flashes empty).
    private func updateThumbnail(for head: Duration?) {
        thumbTask?.cancel()
        guard let head, let controller else { scrubThumb = nil; return }
        thumbTask = Task {
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let image = await controller.scrubThumbnail(at: head)
            if !Task.isCancelled, let image { scrubThumb = image }
        }
    }

    // MARK: Chrome

    /// Another ±10 s on the same side while its badge is up: the same badge
    /// counts up (and bounces), held a little longer; anything else replaces it.
    private func show(_ f: Flash) {
        if let current = flash, current.symbol == f.symbol, f.edge != .center {
            flash?.count += 1
        } else {
            flash = f
        }
        guard let shown = flash else { return }
        Task {
            try? await Task.sleep(for: Pace.of(.milliseconds(shown.count > 1 ? 900 : 650)))
            if flash?.id == shown.id, flash?.count == shown.count { flash = nil }
        }
    }

    private func showChrome() {
        chromeVisible = true
        scheduleHide()
    }

    /// Left alone while it plays, the controls go: 4 s from the video, 20 s
    /// in an open panel (time to read it). Paused, they stay.
    /// (A fifth of that under UI tests: `Pace`.)
    private func scheduleHide() {
        hideTask?.cancel()
        let wait = Pace.of(openPanel != nil ? .seconds(20) : .seconds(4))
        hideTask = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let controller, !controller.transport.isScrubbing, !findingSubtitles, !showsMore, controller.isPlaying else { return }
            if openPanel == .languages, controller.subtitleSearch != .idle { return }      // searching: wait for it
            if openPanel != nil { openPanel = nil; focusVideo() }
            chromeVisible = false
        }
    }
}

/// Under the title while it opens: nothing for a second, then where it's
/// going ("Getting to 42:10…"). Its line is always there, so the title
/// doesn't move when the words come.
private struct SlowStartNote: View {
    let resumingAt: Duration?
    @State private var waited: Duration = .zero
    @Environment(\.theme) private var theme

    var body: some View {
        let message = SlowStart.message(resumingAt: resumingAt, after: waited)
        Text(message ?? " ")
            .font(.detailText.monospacedDigit())
            .foregroundStyle(theme.secondaryText)
            .opacity(message == nil ? 0 : 1)
            .accessibilityHidden(message == nil)
            .accessibilityIdentifier("player.startMessage")
            .task {
                try? await Task.sleep(for: SlowStart.delay)
                withAnimation(Motion.change) { waited = SlowStart.delay }
            }
    }
}

/// Hosts the active backend's video view (AVPlayerLayer-backed, or
/// VLCKit's drawable). Swaps cleanly if the item moves to another backend.
#if canImport(UIKit)
struct VideoSurface: UIViewRepresentable {
    let view: UIView

    final class HostView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds          // VLCKit sizes its output from the drawable's frame
        }

        var hosted: UIView? {
            didSet {
                guard hosted !== oldValue else { return }
                oldValue?.removeFromSuperview()
                if let hosted {
                    hosted.frame = bounds
                    hosted.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    addSubview(hosted)
                }
            }
        }
    }

    func makeUIView(context: Context) -> HostView {
        let host = HostView()
        host.backgroundColor = .black
        host.hosted = view
        return host
    }

    func updateUIView(_ host: HostView, context: Context) {
        host.hosted = view
    }
}
#else
struct VideoSurface: NSViewRepresentable {
    let view: NSView

    /// Never a zero size: VLCKit's OpenGL view on the Mac asserts (and the
    /// app aborts) when it draws at 0×0 — which a host mid-layout, before
    /// SwiftUI has sized it, briefly is.
    ///
    /// VLCKit sizes its output from the drawable's frame, and each new size
    /// re-creates it (and re-renders subtitles at that size): a window being
    /// dragged to a new size did that every frame, 40 ms each. Mid-drag the
    /// video keeps its size, centred, and takes the new one when the drag
    /// pauses (100 ms without a change) or ends.
    final class HostView: NSView {
        private var settle = 0

        override func layout() {
            super.layout()
            guard let hosted, !bounds.isEmpty else { return }
            if inLiveResize || LiveResize.shared.isActive, !hosted.frame.isEmpty {
                hosted.setFrameOrigin(NSPoint(x: ((bounds.width - hosted.frame.width) / 2).rounded(),
                                              y: ((bounds.height - hosted.frame.height) / 2).rounded()))
                settle += 1
                let mine = settle
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    guard let self, self.settle == mine, let hosted = self.hosted, !self.bounds.isEmpty else { return }
                    hosted.frame = self.bounds
                }
                return
            }
            hosted.frame = bounds
        }

        var hosted: NSView? {
            didSet {
                guard hosted !== oldValue else { return }
                oldValue?.removeFromSuperview()
                if let hosted {
                    if !bounds.isEmpty { hosted.frame = bounds }
                    hosted.autoresizingMask = []                // sized in layout()
                    addSubview(hosted)
                }
            }
        }
    }

    func makeNSView(context: Context) -> HostView {
        let host = HostView()
        host.wantsLayer = true
        host.clipsToBounds = true
        host.layer?.backgroundColor = NSColor.black.cgColor
        host.hosted = view
        return host
    }

    func updateNSView(_ host: HostView, context: Context) {
        host.hosted = view
    }
}
#endif

/// WebVTT text over AVPlayer, in the user's subtitle preset — and over
/// VLCKit once the memory guard has swapped its ASS for plain subtitles.
/// (Otherwise VLCKit draws its own, with the preset passed to its text renderer.)
struct SubtitleOverlay: View {
    let cue: String?
    let scale: Double
    var style: SubtitleStyle = .classic
    var font: SubtitleFont = .system
    let raised: Bool
    /// Width ÷ height of the picture (nil: not known yet — the whole screen).
    var videoAspect: CGFloat? = nil
    /// Over the whole screen; false: in the split's picture, inside the safe area.
    var fullBleed = true

    var body: some View {
        GeometryReader { geo in
            if let cue {
                if Platform.isTV {
                    SubtitleText(cue, style: style, scale: scale, font: font)
                        .frame(maxWidth: geo.size.width * 0.8)
                        .position(x: geo.size.width / 2, y: geo.size.height - (raised ? 300 : 110))
                        .accessibilityIdentifier("subtitle.text")
                } else {
                    // On the picture, not the screen: in portrait the picture is
                    // a band across the middle, and the words sat far below it.
                    // Sized from the picture too (the TV's 46 pt was enormous on
                    // a phone), and clear of the controls when they're up.
                    let rect = Self.picture(in: geo.size, aspect: videoAspect)
                    let base = max(15, min(40, rect.height * 0.05))
                    let bottom = min(rect.maxY - rect.height * 0.06, geo.size.height - (raised ? Self.controlsHeight : 20))
                    SubtitleText(cue, style: style, scale: scale, font: font, baseSize: base)
                        .frame(maxWidth: rect.width * 0.88)
                        .frame(width: geo.size.width, height: max(0, bottom), alignment: .bottom)
                        .position(x: rect.midX, y: max(0, bottom) / 2)
                        .accessibilityIdentifier("subtitle.text")
                }
            }
        }
        .ignoresSafeArea(edges: fullBleed ? .all : [])
        .allowsHitTesting(false)
        .animation(nil, value: cue)
    }
}

extension SubtitleOverlay {
    /// The title and timeline at the bottom when the controls are up (off the TV).
    static var controlsHeight: CGFloat { TouchMetrics.controlsHeight }

    /// Where an aspect-fitted picture sits in a space.
    static func picture(in size: CGSize, aspect: CGFloat?) -> CGRect {
        guard let aspect, aspect > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let fitted = size.width / size.height > aspect
            ? CGSize(width: size.height * aspect, height: size.height)
            : CGSize(width: size.width, height: size.width / aspect)
        return CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }
}

/// "Stats for nerds": which engine, which decoder, why.
struct EngineStatsView: View {
    let stats: EngineStats
    let format: VideoFormatInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("\(stats.engineName) · \(stats.method)").font(.labelText.bold())
            Text("Video: \(stats.video)").font(.fineText)
            Text("Audio: \(stats.audio)").font(.fineText)
            HStack(spacing: Space.l) {
                if let mbps = stats.bitrateMbps { Text("\(mbps.formatted(.number.precision(.fractionLength(1)))) Mb/s") }
                Text("buf \(Int(stats.bufferedSeconds))s")
                Text("drop \(stats.droppedFrames)")
                if stats.lostAudioBuffers > 0 { Text("aud \(stats.lostAudioBuffers)") }
                Text("stalls \(stats.stalls)")
            }
            .font(.fineText.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            if !stats.notes.isEmpty {
                Text("Why: " + stats.notes.joined(separator: "; ")).font(.fineText).foregroundStyle(.secondary)
            }
        }
        .padding(Layout.device == .phone ? Space.m : Space.xl)
        .overVideoPanel(cornerRadius: Radius.medium)
        .frame(maxWidth: Layout.pick(tv: 900, mac: 480, pad: 520, phone: 360), alignment: .leading)
    }
}

import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import PlaybackCore
import SwiftUI

/// What Up and Down open over the picture on the TV: Audio & Subtitles at
/// the top, More along the bottom.
enum CompassPanel: Hashable {
    case languages, more
}

/// More's tabs (the TV's panel, the sheet and the split's panel off it):
/// what it is, what you've lined up after it, and how it plays.
enum MoreTab: String, CaseIterable, Hashable, Identifiable {
    case info, upNext, playback

    var id: Self { self }

    var title: String {
        switch self {
        case .info: "Info"
        case .upNext: "Up Next"
        case .playback: "Playback"
        }
    }
}

/// A short-lived glyph confirming a press (pause, play, ±10 s): the kit's
/// `PressFlash`, drawn by `FlashOverlay`.
typealias Flash = PressFlash

extension PressFlash {
    init(_ kind: TransportModel.Feedback.Kind) {
        switch kind {
        case .play: self.init(symbol: "play.fill", edge: .center)
        case .pause: self.init(symbol: "pause.fill", edge: .center)
        case .skipBack: self.init(symbol: "gobackward.10", edge: .leading)
        case .skipForward: self.init(symbol: "goforward.10", edge: .trailing)
        }
    }
}

/// A few plain words at the top of the picture for a few seconds (the
/// player changed something by itself: simpler subtitles).
struct PlayerNotice: View {
    let words: String?

    var body: some View {
        VStack {
            if let words {
                Text(words)
                    .font(.detailText)
                    .foregroundStyle(VideoInk.primary)
                    .padding(.horizontal, Space.l)
                    .padding(.vertical, Space.s)
                    .overVideoPanel(cornerRadius: Radius.l)
                    .accessibilityIdentifier("player.notice")
                    .transition(.opacity)
            }
        }
        .padding(.top, Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.25), value: words)
        .allowsHitTesting(false)
    }
}

/// The TV's controls, in the title-safe area like the system player's: the
/// timeline along the foot with quiet words under it — the time, More (Down)
/// in the middle, what's left and when it ends — and Audio & Subtitles (Up)
/// at the top. Left and Right skip 10 s, said nowhere (everyone knows); in an
/// intro, Skip Intro sits over the timeline's end, and Right does it. None of
/// it takes focus: the remote acts on the video, and Up and Down open panels.
struct CompassChrome: View {
    @Environment(AppModel.self) private var app
    let controller: PlayerController
    let engine: any PlayerEngine
    let scrubTime: Duration?
    let scrubThumb: CGImage?
    /// The hints and the timeline (false: a segment's Skip alone).
    let full: Bool
    /// "Skip Intro" while one plays: Right does it.
    let segment: String?

    var body: some View {
        let length = engine.duration ?? controller.item.runtime ?? .zero
        VStack(spacing: 0) {
            if full {
                ControlHint(symbol: "chevron.up", title: "Audio & Subtitles", detail: subtitles)
                    .accessibilityIdentifier("edge.up")
            }
            Spacer(minLength: 0)
            if let segment {
                PillFace(segment, size: .small, prominent: true, alwaysShowsTitle: true) { PillSymbol("forward.end.fill", size: .small) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.bottom, full ? Space.l : 0)
                    .accessibilityIdentifier("edge.right")
            }
            if full {
                Timeline(time: controller.displayTime, duration: length, scrubTime: scrubTime, scrubThumb: scrubThumb,
                         paused: engine.status == .paused, showsTimes: false)
                // Info in the middle of the screen, whatever the times' widths
                // (between two spacers it sat off to the shorter side).
                HStack(alignment: .firstTextBaseline) {
                    Text(controller.displayTime.clockString)
                    Spacer()
                    Text(remaining(length))
                }
                .overlay {
                    ControlHint(symbol: "chevron.down", title: "Info", detail: more)
                        .fixedSize()
                        .opacity(scrubTime == nil ? 1 : 0)
                        .accessibilityIdentifier("edge.down")
                }
                .font(.detailText.weight(.medium).monospacedDigit())
                .foregroundStyle(VideoInk.secondary)
                .padding(.top, Space.s)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(!full ? "transport.hidden" : engine.status == .paused ? "transport.paused" : "transport.playing")
    }

    /// "English", "Off" — the language alone, not the track's whole label.
    private var subtitles: String {
        if controller.foundSubtitle != nil { return "Found" }
        guard let index = controller.selectedSubtitle, let stream = controller.subtitleOptions.first(where: { $0.index == index }) else { return "Off" }
        return TrackNames.language(stream)
    }

    /// With a sleep timer on, when it stops.
    private var more: String? {
        let timer = app.sleepTimer
        return timer.mode == .endOfItem ? "Stops after this" : timer.shortLabel.map { "Stops in \($0)" }
    }

    /// "−28:56 · Ends 10:15 PM" (playing in the background, no end).
    private func remaining(_ length: Duration) -> String {
        let left = max(.zero, length - controller.displayTime)
        guard !controller.isBackground, length >= .seconds(60) else { return "−" + left.clockString }
        let end = Date.now.addingTimeInterval(left.seconds / Double(max(0.1, engine.rate)))
        return "−" + left.clockString + "  ·  Ends " + end.formatted(date: .omitted, time: .shortened)
    }
}

/// Progress, times, and — while scrubbing — a frame preview above the head
/// (the kit's `ScrubBar`, in times).
struct Timeline: View {
    let time: Duration
    let duration: Duration
    let scrubTime: Duration?
    let scrubThumb: CGImage?
    let paused: Bool
    /// The times under the bar (the TV sets its own, with More between them).
    var showsTimes = true
    /// Touch and the pointer: drag along the bar, let go to seek there.
    var seek: ((Duration) -> Void)? = nil

    var body: some View {
        VStack(spacing: Space.s) {
            ScrubBar(played: fraction(time), head: scrubTime.map(fraction), preview: scrubThumb,
                     label: { at($0).clockString }, seek: seek.map { seek in { seek(at($0)) } })
            if showsTimes {
                HStack {
                    Text(time.clockString)
                    Spacer()
                    Text("−" + max(.zero, duration - time).clockString)
                }
                .font(.detailText.monospacedDigit().weight(.medium))
                .foregroundStyle(VideoInk.secondary)
            }
        }
    }

    private func at(_ f: Double) -> Duration { .seconds(duration.seconds * min(1, max(0, f))) }

    private func fraction(_ t: Duration) -> Double {
        guard duration > .zero else { return 0 }
        return min(1, max(0, t.seconds / duration.seconds))
    }
}

/// "Find Subtitles": searching, then what was found — the best first,
/// called out only when it's a clear fit; the rest by how well they match.
struct FoundSubtitles: View {
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void

    var body: some View {
        switch controller.subtitleSearch {
        case .idle:
            EmptyView()
        case .searching:
            HStack(spacing: Space.s) {
                ProgressView()
                Text("Searching…").foregroundStyle(VideoInk.secondary)
            }
            .padding(Space.m)
            .focusable()
            .focused(focus, equals: .option("sub-searching"))
        case .failed(let message):
            Text(message)
                .font(.detailText)
                .foregroundStyle(VideoInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Space.m)
                .focusable()
                .focused(focus, equals: .option("sub-failed"))
        case .results(let found):
            ScrollView {
                VStack(spacing: Space.xs) {
                    ForEach(Array(found.enumerated()), id: \.element.id) { i, sub in
                        Option(title: sub.name, detail: Self.detail(sub, best: i == 0), selected: controller.foundSubtitle?.id == sub.id,
                               id: "found-\(sub.id)", focus: focus) {
                            Task { await controller.use(sub) }
                            close()
                        }
                    }
                }
                .padding(.vertical, Space.xs)
            }
            .tvScrollClipDisabled()
            .frame(maxHeight: Size.panelList)
        }
    }

    /// Sure enough to say so.
    static func isClearFit(_ sub: FoundSubtitle) -> Bool { sub.confidence >= 0.8 }

    /// "Best match · 94%" for a clear fit at the top; else "46% match".
    static func detail(_ sub: FoundSubtitle, best: Bool) -> String {
        best && isClearFit(sub) ? "Best match · \(sub.confidenceText)" : "\(sub.confidenceText) match"
    }
}

/// Onto `target` once a panel's buttons are in the focus graph (an
/// immediate assignment can land before they exist and leave focus behind).
private struct FocusOnAppear: ViewModifier {
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let target: PlayerView.PlayerFocus
    let isInside: (PlayerView.PlayerFocus?) -> Bool

    func body(content: Content) -> some View {
        content
            .defaultFocus(focus, target)
            .task {
                for _ in 0..<5 where !isInside(focus.wrappedValue) {
                    focus.wrappedValue = target
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
    }
}

/// Up on the TV: Audio & Subtitles, as the system's own player has it — the
/// subtitles and the audio side by side, a check on each one playing.
/// Choosing one closes it; Left and Right go between the two. Find
/// Subtitles searches the server, and what it finds takes the Subtitles
/// column (Menu steps back to the list).
struct LanguagesOverlay: View {
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void

    var body: some View {
        Panel {
            HStack(alignment: .top, spacing: Space.xs) {
                column(controller.subtitleSearch == .idle ? "Subtitles" : "Found Subtitles") {
                    SubtitleOptions(controller: controller, focus: focus, close: close)
                }
                column("Audio") {
                    AudioOptions(controller: controller, focus: focus, close: close)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(duration: 0.3), value: controller.subtitleSearch)
        .onChange(of: controller.subtitleSearch) { _, now in
            // Searching → results: focus onto the best match.
            guard now != .idle else { return }
            Task {
                for _ in 0..<5 {
                    try? await Task.sleep(for: .milliseconds(40))
                    focus.wrappedValue = defaultOption
                }
            }
        }
        .onDisappear { if controller.subtitleSearch != .idle { controller.subtitleSearch = .idle } }
        .modifier(FocusOnAppear(focus: focus, target: defaultOption) { if case .option = $0 { true } else { false } })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.languages")
    }

    private func column<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title)
                .font(.rowTitle)
                .foregroundStyle(VideoInk.tertiary)
                .padding(.horizontal, Space.m)
                .contentTransition(.opacity)
            content()
        }
        .frame(width: Size.panelColumn, alignment: .topLeading)
        .tvFocusSection()
    }

    /// The subtitle playing (or what a search found), so Up and Down go to the ones either side.
    private var defaultOption: PlayerView.PlayerFocus {
        switch controller.subtitleSearch {
        case .results(let found): .option(found.first.map { "found-\($0.id)" } ?? "sub-find")
        case .searching: .option("sub-searching")
        case .failed: .option("sub-failed")
        case .idle: .option(controller.foundSubtitle != nil ? "sub-found" : controller.selectedSubtitle.map { "sub-\($0)" } ?? "sub-off")
        }
    }
}

/// Off, each track, what a search found, and Find Subtitles — or, while
/// searching, what it's finding.
private struct SubtitleOptions: View {
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void

    var body: some View {
        if controller.subtitleSearch == .idle {
            // As tall as its rows, up to a panel's list; past that it scrolls.
            ViewThatFits(in: .vertical) {
                options
                ScrollView { options }
                    .tvScrollClipDisabled()
            }
            .frame(maxHeight: Size.panelList)
        } else {
            FoundSubtitles(controller: controller, focus: focus, close: close)
        }
    }

    private var options: some View {
        VStack(spacing: Space.xs) {
            Option(title: "Off", detail: nil, selected: controller.selectedSubtitle == nil && controller.foundSubtitle == nil, id: "sub-off", focus: focus) {
                Task { await controller.selectSubtitle(nil) }
                close()
            }
            ForEach(controller.subtitleOptions, id: \.index) { stream in
                Option(title: TrackNames.name(stream), detail: TrackNames.note(stream), selected: controller.selectedSubtitle == stream.index,
                       id: "sub-\(stream.index)", focus: focus) {
                    Task { await controller.selectSubtitle(stream.index) }
                    close()
                }
            }
            if let found = controller.foundSubtitle {
                Option(title: found.name, detail: "\(found.confidenceText) match", selected: true, id: "sub-found", focus: focus) { close() }
            }
            Option(title: "Find Subtitles…", detail: nil, selected: false, id: "sub-find", focus: focus, symbol: "magnifyingglass") {
                Task { await controller.findSubtitles() }
            }
        }
        .padding(.vertical, Space.xs)
    }
}

/// Each audio track, the one playing checked.
private struct AudioOptions: View {
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void

    var body: some View {
        VStack(spacing: Space.xs) {
            ForEach(controller.audioOptions) { track in
                Option(title: track.title, detail: track.detail, selected: controller.engine?.selectedAudioTrack == track.id, id: "audio-\(track.id)", focus: focus) {
                    Task { await controller.selectAudio(track.id) }
                    close()
                }
            }
        }
        .padding(.vertical, Space.xs)
    }
}

/// How a track is named in the menus (and on the phone remote).
enum TrackNames {
    /// "English", "English (Forced)" — the language, not the stream's label.
    static func name(_ s: MediaStream) -> String {
        let name = s.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? s.displayTitle ?? "Track \(s.index)"
        return s.isForced == true ? "\(name) (Forced)" : name
    }

    /// "English" — the language alone (the stream's label's first part when
    /// it has none), for saying what's on.
    static func language(_ s: MediaStream) -> String {
        if let code = s.language, let name = Locale.current.localizedString(forLanguageCode: code) { return name }
        let label = s.displayTitle ?? s.title ?? "Track \(s.index)"
        return label.components(separatedBy: " - ").first ?? label
    }

    /// Only what tells two tracks apart: hearing-impaired, a title of its own.
    static func note(_ s: MediaStream) -> String? {
        let label = (s.title ?? "") + " " + (s.displayTitle ?? "")
        if label.contains("SDH") || label.localizedCaseInsensitiveContains("hearing impaired") { return "SDH" }
        guard let title = s.title, !title.isEmpty, title.lowercased() != (s.language ?? "").lowercased() else { return nil }
        return title
    }
}

/// Down on the TV: More — what it is (Info), what you've lined up after it
/// (Up Next, only when you have), and how it plays (Playback: the sleep
/// timer, and Speakers when that's on). Focus on a tab shows it, as
/// tabs do on the TV; Down goes into it, Up from the tabs closes. Opens on Info.
/// A band along the foot of the screen, over the kit's band scrim.
struct MoreOverlay: View {
    @Environment(AppModel.self) private var app
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void
    @State private var tab: MoreTab = .info

    static func tabs(_ controller: PlayerController) -> [MoreTab] {
        MoreTab.allCases.filter { $0 != .upNext || !controller.chosenUpNext.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.s) {
                ForEach(Self.tabs(controller)) { t in
                    Button { focus.wrappedValue = into(t) } label: { CapsuleLabel(t.title, selected: tab == t) }
                        .buttonStyle(BareButtonStyle())
                        .focused(focus, equals: .tab(t))
                        .tvMoveCommand { if $0 == .up { close() } }
                        .accessibilityIdentifier("tab.\(t.rawValue)")
                        .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity)
            .tvFocusSection()
            // One height for every tab, so moving along them never lifts the
            // panel; what's longer (Playback's rows) scrolls inside it.
            Group {
                switch tab {
                case .info: ItemAbout(controller: controller).padding(.horizontal, Space.s)
                case .upNext: upNext
                case .playback:
                    ScrollView(.vertical) {
                        PlaybackOptions(controller: controller, focus: focus, close: close)
                            .padding(.vertical, Space.s)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Size.tabContent, alignment: .top)
            .transition(.opacity)
        }
        .padding(.top, Space.xl)
        // Pinned to the foot of the screen: the content in the title-safe
        // area, the dark under it running to the edges.
        .background { VideoScrim(.band) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeInOut(duration: 0.2), value: tab)
        .onChange(of: focus.wrappedValue) { _, now in if case .tab(let t) = now { tab = t } }
        .modifier(FocusOnAppear(focus: focus, target: .tab(.info)) { now in
            switch now {
            case .tab, .option: true
            default: false
            }
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.more")
    }

    /// Select on a tab: into it, onto what you'd most likely want there.
    private func into(_ t: MoreTab) -> PlayerView.PlayerFocus {
        switch t {
        case .info: .tab(.info)
        case .upNext: .option(controller.chosenUpNext.first.map { "next-\($0.id)" } ?? "next-none")
        case .playback: .option(PlaybackOptions.current(app.sleepTimer))
        }
    }

    /// Up Next on the TV: what you've lined up after this one, across, each
    /// with when it would end; Select plays it now. (Adding is the phone app's.)
    @ViewBuilder private var upNext: some View {
        let list = controller.chosenUpNext
        // In the middle when they fit across (four do); more scroll.
        if list.count <= 4 {
            upNextTiles(list).frame(maxWidth: .infinity)
        } else {
            ScrollView(.horizontal) { upNextTiles(list) }
                .tvScrollClipDisabled()
        }
    }

    /// Each one's clean art (an episode's show's, not a still), the words on
    /// the picture over a fade deep enough to read them.
    private func upNextTiles(_ list: [BaseItem]) -> some View {
        let ends = controller.upNextEnds(list, now: app.queue.now)
        return HStack(alignment: .top, spacing: Layout.cardSpacing) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, next in
                let words = ItemAbout.nextLines(next, after: controller.item)
                let end = i < ends.count ? "ends \(ends[i].formatted(date: .omitted, time: .shortened))" : nil
                Button {
                    app.play(next)
                    close()
                } label: {
                    ArtTile(next, kind: .backdrop, width: Layout.landscapeWidth, title: words.title,
                            detail: [words.detail, end].compactMap { $0 }.joined(separator: " · "))
                }
                .buttonStyle(BareButtonStyle())
                .focused(focus, equals: .option("next-\(next.id)"))
                .accessibilityIdentifier("option.next-\(next.id)")
            }
        }
        .padding(.horizontal, Space.s)
        .padding(.vertical, Space.m)
    }
}

/// Playback on the TV: Speakers (when that's on) and where else it can be
/// controlled from on the left, when to stop on the right.
private struct PlaybackOptions: View {
    let controller: PlayerController
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    let close: () -> Void
    @Environment(AppModel.self) private var app

    /// The sleep timer's row for what it's set to.
    static func current(_ timer: SleepTimer) -> String {
        switch timer.mode {
        case .off: "sleep-off"
        case .endOfItem: "sleep-end"
        case .minutes(let m): SleepTimer.presets.contains(m) ? "sleep-\(m)" : "sleep-off"
        }
    }

    var body: some View {
        let timer = app.sleepTimer
        HStack(alignment: .top, spacing: Space.m) {
            if app.settings.speakersButton || app.settings.allowRemote {
                VStack(alignment: .leading, spacing: Space.m) {
                    if app.settings.speakersButton {
                        // The system's own picker: it focuses and presents itself
                        // (a hidden one pressed from a button of ours didn't).
                        HStack(spacing: Space.m) {
                            SpeakerPickerButton(size: Size.hitTarget)
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text("Speakers").font(.rowTitle.weight(.regular))
                                Text("Choose where the sound plays").font(.smallText).foregroundStyle(VideoInk.secondary)
                            }
                        }
                    }
                    if app.settings.allowRemote {
                        // Not a button: where else this can be played from.
                        HStack(spacing: Space.m) {
                            Image(systemName: "iphone").font(.symbol(Size.iconM, weight: .regular)).frame(width: Size.hitTarget)
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text("Control this with your iPhone").font(.rowTitle.weight(.regular))
                                Text("Open Bumper on an iPhone or iPad on this Wi-Fi").font(.smallText).foregroundStyle(VideoInk.tertiary)
                            }
                        }
                        .foregroundStyle(VideoInk.secondary)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("player.remoteHint")
                    }
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xs)
                .frame(width: Size.panelColumn, alignment: .topLeading)
                .tvFocusSection()
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Stop Playing")
                    .font(.detailText.weight(.semibold))
                    .foregroundStyle(VideoInk.tertiary)
                    .padding(.horizontal, Space.m)
                    .padding(.bottom, Space.xxs)
                Option(title: "Off", detail: nil, selected: !timer.isActive, id: "sleep-off", focus: focus) {
                    timer.reset()
                    close()
                }
                ForEach(SleepTimer.presets, id: \.self) { minutes in
                    Option(title: SleepTimer.stopTitle(minutes), detail: nil, selected: timer.mode == .minutes(minutes), id: "sleep-\(minutes)", focus: focus,
                           trailing: timer.mode == .minutes(minutes) ? timer.shortLabel.map { "Stops in \($0)" } : nil) {
                        timer.set(.minutes(minutes))
                        close()
                    }
                }
                Option(title: SleepTimer.afterTitle(controller.item.kind), detail: nil,
                       selected: timer.mode == .endOfItem, id: "sleep-end", focus: focus) {
                    timer.set(.endOfItem)
                    close()
                }
            }
            .frame(width: Size.panelColumn, alignment: .topLeading)
            .tvFocusSection()
        }
    }
}

/// A choice in a panel over the video: the kit's row, with a check at its
/// end when it's the current one (or a symbol that says what it does), and
/// a state before that ("Stops in 12m"). Focused, it turns white.
private struct Option: View {
    let title: String
    let detail: String?
    let selected: Bool
    let id: String
    var focus: FocusState<PlayerView.PlayerFocus?>.Binding
    var symbol: String? = nil
    /// A state at the end of the row ("Stops in 12m").
    var trailing: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KitRow(title, subtitle: detail, current: selected, style: .overVideo) {
                HStack(spacing: Space.s) {
                    if let trailing { Text(trailing).contentTransition(.numericText()) }
                    Image(systemName: symbol ?? "checkmark")
                        .font(.symbol(Size.iconS))
                        .opacity(selected || symbol != nil ? 1 : 0)
                }
            }
        }
        .buttonStyle(BareButtonStyle())
        .focused(focus, equals: .option(id))
        .accessibilityIdentifier("option.\(id)")
        .accessibilityValue(trailing ?? (selected ? "selected" : ""))
    }
}

/// About what's playing: the art, what it is, what happens (spoiler-safe),
/// who's in it, and what's next.
struct ItemAbout: View {
    let controller: PlayerController
    /// Its name over the overview (the split's panel already has it, by Close).
    var showsName = true
    /// What's next (or who's in it) beside it (the TV's More); the watch page has Up Next for that.
    var showsSide = true
    @Environment(AppModel.self) private var app

    var body: some View {
        let item = controller.item
        HStack(alignment: .top, spacing: Space.l) {
            HStack(alignment: .top, spacing: Space.m) {
                // You're watching it: its own still, never hidden as a spoiler.
                let kind: ArtworkKind = item.kind == .episode ? .still : .backdrop
                Artwork(ArtworkSource.resolve(item, kind), kind: kind, width: Size.still)
                    .frame(width: Size.still, height: Size.still * 9 / 16)
                    .clipShape(.rect(cornerRadius: Radius.s))
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(Self.facts(item)).font(.smallText).foregroundStyle(VideoInk.tertiary).lineLimit(1)
                    if showsName {
                        Text(item.name ?? "").font(.detailText.weight(.semibold)).lineLimit(2)
                    }
                    if let overview = item.overview {                     // you're watching it: no spoiler
                        Text(overview).font(.smallText).foregroundStyle(VideoInk.secondary).lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, Space.xs)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showsSide, sleepStop != nil || controller.upNext != nil || Self.starring(item) != nil || Self.director(item) != nil {
                side(item)
                    .frame(width: controller.upNext != nil && sleepStop == nil ? nil : Layout.landscapeWidth, alignment: .leading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)   // the divider runs the band's height
                    .padding(.leading, Space.l)
                    .overlay(alignment: .leading) { Rectangle().fill(VideoInk.line).frame(width: Size.hairline) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(VideoInk.primary)
    }

    /// What comes after this one — unless the sleep timer stops it first —
    /// or, with nothing after it, who's in it.
    @ViewBuilder private func side(_ item: BaseItem) -> some View {
        if let stop = sleepStop {
            HStack(alignment: .top, spacing: Space.s) {
                Image(systemName: "moon.zzz").font(.smallText.weight(.semibold))
                lines("Sleep Timer", stop, nil)
            }
        } else if let next = controller.upNext {
            // A card the size of the art on the left: the next one's picture
            // (the show's art for an unwatched episode, so no spoiler), its
            // name over the foot of it.
            let words = Self.nextLines(next, after: item)
            ArtTile(next, kind: .landscape, width: Size.still, kicker: "Up Next", title: words.title, detail: words.detail, scale: .compact)
        } else if let starring = Self.starring(item) {
            lines("Starring", starring, Self.director(item).map { "Directed by \($0)" })
        } else if let director = Self.director(item) {
            lines("Directed by", director, nil)
        }
    }

    private func lines(_ label: String, _ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(label).font(.smallText).foregroundStyle(VideoInk.tertiary)
            Text(title).font(.smallText.weight(.semibold)).lineLimit(2)
            if let detail { Text(detail).font(.smallText).foregroundStyle(VideoInk.tertiary).lineLimit(1) }
        }
    }

    /// "Stops after this episode", or "Stops in 18 min" when that comes
    /// before this one ends and the next would start.
    private var sleepStop: String? {
        let timer = app.sleepTimer
        switch timer.mode {
        case .off:
            return nil
        case .endOfItem:
            return "Stops after this \(controller.item.kind == .episode ? "episode" : controller.item.kind == .movie ? "film" : "one")"
        case .minutes:
            guard let left = timer.remaining else { return nil }
            if controller.upNext != nil, let engine = controller.engine, let length = engine.duration,
               left > length - engine.currentTime { return nil }
            return "Stops in \(max(1, Int((left.components.seconds + 59) / 60))) min"
        }
    }

    /// "The Fresh Prince of Bel-Air · S1 · E1 · 23 min · TV-PG";
    /// "1999 · 2 hr 16 min · R · Sci-Fi, Action".
    static func facts(_ item: BaseItem) -> String {
        let episode = item.kind == .episode
        var parts: [String] = []
        if episode, let series = item.seriesName { parts.append(series) }
        if let label = item.episodeLabel { parts.append(label) }
        if !episode, let year = item.productionYear { parts.append(String(year)) }
        if let runtime = item.runtime { parts.append(MetadataLine.runtimeString(runtime)) }
        if let rating = item.officialRating, !rating.isEmpty { parts.append(rating) }
        if !episode, let genres = item.genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// "E2 · Bang the Drum, Ashley" (same season), "S2 · E1 · …" (next
    /// season), a show's name under another show's episode; "Film · 2003".
    static func nextLines(_ next: BaseItem, after item: BaseItem) -> (title: String, detail: String?) {
        let name = next.name ?? ""
        switch next.kind {
        case .episode:
            let sameShow = next.seriesId != nil && next.seriesId == item.seriesId
            let label = sameShow && next.parentIndexNumber == item.parentIndexNumber ? next.indexNumber.map { "E\($0)" } : next.episodeLabel
            return ([label, name].compactMap { $0 }.joined(separator: " · "), sameShow ? nil : next.seriesName)
        case .movie:
            return (name, ["Film", next.productionYear.map(String.init)].compactMap { $0 }.joined(separator: " · "))
        default:
            return (name, next.productionYear.map(String.init))
        }
    }

    /// "Ralph Fiennes, Tony Revolori and Saoirse Ronan"
    static func starring(_ item: BaseItem) -> String? {
        let actors = (item.people ?? []).filter { $0.type == "Actor" }.prefix(3).compactMap(\.name)
        guard let last = actors.last else { return nil }
        return actors.count > 1 ? actors.dropLast().joined(separator: ", ") + " and " + last : last
    }

    static func director(_ item: BaseItem) -> String? {
        (item.people ?? []).first { $0.type == "Director" }?.name
    }
}

public import JellyfinAPI
public import SwiftUI

// The kit's pieces for listening and lists: covers, Now Playing's backdrop and
// progress, the bar under every page while music plays, a row with a wide
// picture (a queue's entry, a download), a label on a card's art, a link in
// words, and a list's heading over the video. Each has a story
// (`KitStory.listeningStories`).

// MARK: - Tokens

extension Size {
    /// A cover beside a page's words: an album's, with its songs below.
    public static let cover = Layout.pick(tv: 460, mac: 300, pad: 300, phone: 300)
    /// A cover that leads its page: a book's, beside its details and chapters.
    public static let coverLarge = Layout.pick(tv: 520, mac: 520, pad: 520, phone: 520)
    /// A cover above a page's words, where the page is narrow.
    public static let coverStacked = Layout.pick(tv: 340, mac: 340, pad: 340, phone: 340)
    /// The cover on a Now Playing laid out at a fixed size (an audiobook's).
    public static let playingCover = Layout.pick(tv: 600, mac: 420, pad: 420, phone: 280)
    /// An artist's (or a person's) picture leading their page.
    public static let portrait = Layout.pick(tv: 260, mac: 140, pad: 140, phone: 140)
    /// A column of times at a row's end (a chapter's length), so the rows line up.
    public static let timeColumn = Layout.pick(tv: 130, mac: 76, pad: 76, phone: 76)
    /// The tallest a list in a box of its own gets (a book's chapters beside its cover).
    public static let listBox = Layout.pick(tv: 420, mac: 420, pad: 420, phone: 420)
}

extension Layout {
    /// The most square cards (albums, artists) a grid puts in a row.
    public static let squareColumnsMax = Int(pick(tv: 6, mac: 8, pad: 8, phone: 8))
}

extension Font {
    /// The name of what's playing, beside its cover (Now Playing).
    public static var playingTitle: Font { Layout.device == .tv ? .title2.bold() : .title3.bold() }
    /// The line under it: the artist, the author.
    public static var playingSubtitle: Font { Layout.device == .tv ? .title3 : .body }
}

// MARK: - Covers

/// A cover: an album's, a book's, what's playing — square with rounded
/// corners, or round (an artist). It sits above the page on a shadow; on Now
/// Playing (`.playing`) the corners and the shadow are bigger, and while
/// `paused` it sinks back a little.
public struct CoverArt: View {
    public enum Shape: Sendable { case rounded, circle }
    public enum Style: Sendable {
        /// On a page: an album's, a book's, an artist's.
        case page
        /// Now Playing's, over the dark backdrop.
        case playing
    }

    let item: BaseItem?
    let size: CGFloat
    let shape: Shape
    let style: Style
    let paused: Bool

    public init(_ item: BaseItem?, size: CGFloat, shape: Shape = .rounded, style: Style = .page, paused: Bool = false) {
        self.item = item
        self.size = size
        self.shape = shape
        self.style = style
        self.paused = paused
    }

    public var body: some View {
        let playing = style == .playing
        Group {
            if let item {
                Artwork(item: item, kind: .poster, width: size)
            } else {
                VideoInk.fill
            }
        }
        .frame(width: size, height: size)
        .clipShape(clip)
        .shadow(color: .black.opacity(playing ? 0.5 : 0.4), radius: playing ? 40 : 24, y: playing ? 20 : 12)
        .scaleEffect(paused ? 0.92 : 1)
        .animation(.spring(duration: 0.45), value: paused)
    }

    private var clip: AnyShape {
        switch shape {
        case .circle: AnyShape(.circle)
        case .rounded: AnyShape(.rect(cornerRadius: style == .playing ? Radius.l : Radius.m))
        }
    }
}

/// Behind Now Playing: what's playing, blown up and dimmed over black, light
/// words over it whatever the theme. Music's is blurred; a book's is only dimmed.
public struct CoverBackdrop: View {
    public enum Style: Sendable { case blurred, dimmed }
    let item: BaseItem?
    let style: Style

    public init(_ item: BaseItem?, style: Style = .blurred) {
        self.item = item
        self.style = style
    }

    public var body: some View {
        ZStack {
            VideoInk.backdrop.ignoresSafeArea()
            if let item {
                Group {
                    switch style {
                    case .blurred:
                        Artwork(item: item, kind: .poster, width: 400)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(1.8)
                            .blur(radius: 60)
                            .opacity(0.55)
                    case .dimmed:
                        Artwork(item: item, kind: .poster, width: 600)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(1.6)
                            .opacity(0.25)
                    }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            LinearGradient(colors: style == .blurred ? [.black.opacity(0.25), .black.opacity(0.75)] : [.black.opacity(0.3), .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }
}

// MARK: - Playback

/// How far through what's playing (Now Playing): a bar — a scrubber where it
/// can seek by touch or pointer (`onSeek`; the TV seeks with its remote) —
/// with the time gone, the time left, and a note between them ("2 h left").
/// Light on dark, over Now Playing's backdrop.
public struct PlaybackProgress: View {
    let position: Double
    let duration: Double
    let note: String?
    let onSeek: ((Double) -> Void)?
    let scrubberIdentifier: String?
    /// Held while the scrubber is dragged, before it seeks.
    @State private var scrubbing: Double?

    public init(position: Double, duration: Double, note: String? = nil, scrubberIdentifier: String? = nil, onSeek: ((Double) -> Void)? = nil) {
        self.position = position
        self.duration = duration
        self.note = note
        self.scrubberIdentifier = scrubberIdentifier
        self.onSeek = onSeek
    }

    public var body: some View {
        let length = max(1, duration)
        let at = scrubbing ?? min(max(0, position), length)
        VStack(alignment: .leading, spacing: Space.xs) {
            bar(at: at, length: length)
            HStack {
                Text(Self.clock(at))
                Spacer()
                if let note {
                    Text(note).foregroundStyle(VideoInk.tertiary)
                    Spacer()
                }
                Text("−" + Self.clock((length - at).rounded(.up)))
            }
            .font(.smallText.monospacedDigit())
            .foregroundStyle(VideoInk.secondary)
        }
    }

    @ViewBuilder private func bar(at: Double, length: Double) -> some View {
        #if os(tvOS)
        track(at / length)
        #else
        if let onSeek {
            Slider(value: Binding(get: { at }, set: { scrubbing = $0 }), in: 0...length) { editing in
                if !editing, let t = scrubbing { onSeek(t); scrubbing = nil }
            }
            .tint(VideoInk.primary)
            .accessibilityIdentifier(scrubberIdentifier ?? "")
        } else {
            track(at / length)
        }
        #endif
    }

    private func track(_ fraction: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(VideoInk.line)
                Capsule().fill(VideoInk.primary).frame(width: max(Size.bar, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: Size.bar)
    }

    /// "3:42", "1:02:07".
    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// What's playing, under every page (iPhone and iPad: the tab bar's
/// accessory; the Mac: a bar of its own): its cover, its name and the line
/// under it — tap for Now Playing — then Play/Pause and Next.
public struct PlayingBar: View {
    let item: BaseItem?
    let title: String
    let subtitle: String?
    let isPlaying: Bool
    let identifier: String?
    let open: () -> Void
    let playPause: () -> Void
    let next: () -> Void
    @Environment(\.theme) private var theme

    /// The cover, and each control's square.
    private static let thumb = Layout.pick(tv: 64, mac: 36, pad: 36, phone: 36)

    public init(item: BaseItem?, title: String, subtitle: String?, isPlaying: Bool, identifier: String? = nil,
                open: @escaping () -> Void, playPause: @escaping () -> Void, next: @escaping () -> Void) {
        self.item = item
        self.title = title
        self.subtitle = subtitle
        self.isPlaying = isPlaying
        self.identifier = identifier
        self.open = open
        self.playPause = playPause
        self.next = next
    }

    public var body: some View {
        HStack(spacing: Space.m) {
            Button(action: open) {
                HStack(spacing: Space.m) {
                    if let item {
                        Artwork(item: item, kind: .poster, width: Size.thumb)
                            .frame(width: Self.thumb, height: Self.thumb)
                            .clipShape(.rect(cornerRadius: Radius.xs))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(theme.secondaryText).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier ?? "")
            control(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", action: playPause)
            control("forward.fill", label: "Next", action: next)
        }
        .foregroundStyle(theme.primaryText)
        .padding(.horizontal, Space.m)
        .modifier(PlayingBarBackground())
    }

    private func control(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).frame(width: Self.thumb, height: Self.thumb)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The Mac's bar has its own material; the iPhone's sits in the tab bar's
/// accessory, which has one already.
private struct PlayingBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.padding(.vertical, 8).background(.bar).overlay(alignment: .top) { Divider() }
        #else
        content
        #endif
    }
}

// MARK: - Rows and labels

/// One thing in a list of things to watch, on a surface of its own: when it
/// starts and its picture at the start, its title and a line under it, how
/// far it's got, and controls at the end. A queue's entry, a download on its way.
public struct MediaRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let time: String?
    let warns: Bool
    let item: BaseItem?
    let progress: Double?
    let trailing: Trailing
    @Environment(\.theme) private var theme

    private static var timeWidth: CGFloat { Layout.pick(tv: 150, mac: 90, pad: 90, phone: 80) }
    private static var artWidth: CGFloat { Layout.pick(tv: 220, mac: 160, pad: 160, phone: 112) }
    private static var progressWidth: CGFloat { Layout.pick(tv: 420, mac: 420, pad: 420, phone: 420) }

    /// `time` turns the warning colour when it `warns` (a plan that runs past its end).
    public init(_ title: String, subtitle: String? = nil, time: String? = nil, warns: Bool = false, artwork item: BaseItem? = nil,
                progress: Double? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.time = time
        self.warns = warns
        self.item = item
        self.progress = progress
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Space.l) {
            if let time {
                Text(time).font(.rowTitle.monospacedDigit()).foregroundStyle(warns ? theme.warning : theme.primaryText)
                    .frame(width: Self.timeWidth, alignment: .leading)
            }
            if let item {
                Artwork(item: item, kind: .landscape, width: Self.artWidth)
                    .frame(width: Self.artWidth, height: Self.artWidth * 9 / 16)
                    .clipShape(.rect(cornerRadius: Radius.m))
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.rowTitle).foregroundStyle(theme.primaryText).lineLimit(1)
                if let subtitle { Text(subtitle).font(.smallText).foregroundStyle(theme.secondaryText).lineLimit(1) }
                if let progress { ProgressStrip(progress).frame(maxWidth: Self.progressWidth) }
            }
            Spacer(minLength: Space.s)
            HStack(spacing: Space.s) { trailing }
        }
        .kitSurface()
    }
}

extension MediaRow where Trailing == EmptyView {
    public init(_ title: String, subtitle: String? = nil, time: String? = nil, warns: Bool = false, artwork item: BaseItem? = nil, progress: Double? = nil) {
        self.init(title, subtitle: subtitle, time: time, warns: warns, artwork: item, progress: progress) { EmptyView() }
    }
}

/// A short label on a card's picture: when it starts, "Suggested". Light,
/// with dark words; the warning colour when it warns (past a plan's end).
public struct ArtTag: View {
    let text: String
    let symbol: String?
    let warns: Bool
    @Environment(\.theme) private var theme

    public init(_ text: String, symbol: String? = nil, warns: Bool = false) {
        self.text = text
        self.symbol = symbol
        self.warns = warns
    }

    public var body: some View {
        HStack(spacing: Space.xs) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.labelText.weight(.bold))
        .foregroundStyle(warns ? Color.white : Color.black)
        .padding(.horizontal, Space.s)
        .padding(.vertical, Space.xs)
        .background(warns ? theme.warning.opacity(0.9) : Color.white.opacity(0.9), in: .capsule)
    }
}

/// Words that open something (an album's artist): in the accent colour, with
/// the system's focus and pointer looks.
public struct LinkText: View {
    let title: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title).font(.headingText).foregroundStyle(theme.accent)
        }
        .buttonStyle(.borderless)
    }
}

/// A list's heading over the video (Up Next): its name, a quiet note beside
/// it, and — where there's no remote's Menu to go back with — Done.
public struct ListHeading: View {
    let title: String
    let note: String?
    let done: (() -> Void)?

    public init(_ title: String, note: String? = nil, done: (() -> Void)? = nil) {
        self.title = title
        self.note = note
        self.done = done
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text(title).font(.headingText).foregroundStyle(VideoInk.primary).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.smallText).foregroundStyle(VideoInk.tertiary) }
            Spacer(minLength: 0)
            if !Platform.isTV, let done {
                Button("Done", action: done).buttonStyle(.borderless).foregroundStyle(VideoInk.primary)
            }
        }
    }
}

// MARK: - Stories

extension KitStory {
    /// Listening and lists: wired into `KitStory.all` with the other groups.
    public static var listeningStories: [KitStory] { [
        KitStory("cover", group: .media, name: "Cover",
                 summary: "An album's, a book's or what's playing: square, or round for an artist. Bigger corners and shadow on Now Playing; it sinks back while paused.",
                 knobs: [.choice("shape", "Shape", ["rounded", "circle"]), .choice("style", "Style", ["page", "playing"]), .toggle("paused", "Paused")],
                 presets: [KitPreset("Album"), KitPreset("Artist", ["shape": "circle"]), KitPreset("Playing", ["style": "playing"]),
                           KitPreset("Paused", ["style": "playing", "paused": "true"])]) { v in
            let playing = v.string("style") == "playing"
            CoverArt(KitSamples.album(), size: Size.portrait, shape: v.string("shape") == "circle" ? .circle : .rounded,
                     style: playing ? .playing : .page, paused: v.bool("paused"))
                .padding(Space.xl)
                .background(playing ? VideoInk.backdrop : .clear)
        },
        KitStory("cover.backdrop", group: .media, name: "Cover backdrop",
                 summary: "Behind Now Playing: what's playing, blown up and dimmed over black (blurred for music).",
                 knobs: [.choice("style", "Style", ["blurred", "dimmed"])],
                 presets: [KitPreset("Music"), KitPreset("Audiobook", ["style": "dimmed"])],
                 canvas: CGSize(width: 640, height: 360)) { v in
            CoverBackdrop(KitSamples.album(), style: v.string("style") == "dimmed" ? .dimmed : .blurred)
        },
        KitStory("playback.progress", group: .feedback, name: "Playback progress",
                 summary: "How far through what's playing, on Now Playing: a bar (a scrubber where it can seek by touch or pointer), the time gone and left, a note between.",
                 knobs: [.number("position", "Position", 0...1, 0.35), .text("note", "Note", ""), .toggle("seeks", "Seeks")],
                 presets: [KitPreset("Song"), KitPreset("Scrubber", ["seeks": "true"]), KitPreset("Book, with a note", ["note": "2 h 14 min left"])],
                 canvas: CGSize(width: 640, height: 0)) { v in
            PlaybackProgress(position: v.double("position") * 222, duration: 222, note: v.optional("note"), onSeek: v.bool("seeks") ? { _ in } : nil)
                .padding(Space.l)
                .background(VideoInk.backdrop)
        },
        KitStory("playingBar", group: .controls, name: "Playing bar",
                 summary: "What's playing, under every page (the tab bar's accessory, the Mac's bar): tap for Now Playing; Play/Pause and Next.",
                 knobs: [.text("title", "Title", "Still Rising"), .text("subtitle", "Subtitle", "The Test Pattern"), .toggle("playing", "Playing", true)],
                 presets: [KitPreset("Playing"), KitPreset("Paused", ["playing": "false"])],
                 canvas: CGSize(width: 420, height: 0)) { v in
            PlayingBar(item: KitSamples.album(), title: v.string("title"), subtitle: v.optional("subtitle"), isPlaying: v.bool("playing"),
                       open: {}, playPause: {}, next: {})
        },
        KitStory("row.media", group: .lists, name: "Media row",
                 summary: "A thing to watch on a surface of its own: when it starts and its picture, a title and a line, how far it's got, controls at the end. The queue's entries, downloads on their way.",
                 knobs: [.text("title", "Title", "Coastline"), .text("subtitle", "Subtitle", "S2 E5 · The Lighthouse Keeper · 47 min"),
                         .text("time", "Time", "9:40 PM"), .toggle("warns", "Warns"), .toggle("art", "Picture", true), .number("progress", "Progress", 0...1, 0)],
                 presets: [KitPreset("Queue entry"), KitPreset("Runs over", ["warns": "true", "time": "11:52 PM"]),
                           KitPreset("Download", ["time": "", "art": "false", "subtitle": "1.2 GB of 3.4 GB", "progress": "0.35"])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            MediaRow(v.string("title"), subtitle: v.optional("subtitle"), time: v.optional("time"), warns: v.bool("warns"),
                     artwork: v.bool("art") ? KitSamples.episode() : nil, progress: v.double("progress") == 0 ? nil : v.double("progress")) {
                Pill("Earlier", systemImage: "arrow.up", size: .small) {}
                Pill("Remove", systemImage: "xmark", size: .small) {}
            }
        },
        KitStory("artTag", group: .feedback, name: "Art tag",
                 summary: "A short label on a card's picture: when it starts, “Suggested”. The warning colour past a plan's end.",
                 knobs: [.text("text", "Text", "9:40 PM"), .toggle("symbol", "Symbol"), .toggle("warns", "Warns")],
                 presets: [KitPreset("Time"), KitPreset("Suggested", ["symbol": "true", "text": "Suggested · 10:30 PM"]), KitPreset("Runs over", ["warns": "true"])]) { v in
            ArtTag(v.string("text"), symbol: v.bool("symbol") ? "sparkles" : nil, warns: v.bool("warns"))
                .padding(Space.m)
                .background(VideoInk.scrim)
        },
        KitStory("linkText", group: .controls, name: "Link text",
                 summary: "Words that open something: an album's artist. The accent colour; the system's focus and pointer looks.",
                 knobs: [.text("title", "Title", "The Test Pattern")]) { v in
            LinkText(v.string("title")) {}
        },
        KitStory("heading.list", group: .lists, name: "List heading",
                 summary: "A list's heading over the video (Up Next): its name, a quiet note, and Done where there's no remote.",
                 knobs: [.text("title", "Title", "Up Next"), .text("note", "Note", "then from the top")],
                 presets: [KitPreset("With note"), KitPreset("Title only", ["note": ""])],
                 canvas: CGSize(width: 520, height: 0)) { v in
            ListHeading(v.string("title"), note: v.optional("note")) {}
                .padding(Space.l)
                .background(VideoInk.backdrop)
        },
    ] }
}

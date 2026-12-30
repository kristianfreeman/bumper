import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import Observation
import PlaybackCore
import SwiftUI

// MARK: - Library

@MainActor
@Observable
final class AudiobookLibraryModel {
    private(set) var sections: [BrowseSection] = []
    private(set) var lede: String?
    private(set) var loadFailed = false

    nonisolated private struct CachedBooks: Codable, Sendable {
        let sections: [BrowseSection]
        let lede: String?
    }

    /// Every books library's audiobooks, as one collection. Fetches each library
    /// once (in parallel) with `dateCreated` and sorts recent books in memory
    /// instead of downloading all audiobook files twice.
    func load(libraries: [BaseItem], client: JellyfinClient, app: AppModel) async {
        let cacheKey = "audiobooks-" + libraries.map(\.id).joined(separator: "-")
        if sections.isEmpty, let cached = await ContentCache.shared.value(CachedBooks.self, for: cacheKey) {
            sections = cached.sections
            lede = cached.lede
        }

        let results: [[Audiobook]?] = await withTaskGroup(of: [Audiobook]?.self) { group in
            for library in libraries {
                group.addTask {
                    var q = ItemQuery(parentId: library.id, includeItemTypes: [.audioBook], sortBy: ["SortName"], sortOrder: .ascending, limit: 2000)
                    q.fields = ItemField.card + [.chapters, .overview, .dateCreated]
                    q.enableTotalRecordCount = false
                    guard let files = try? await client.items(q).items else { return nil }
                    return Audiobook.group(files, libraryId: library.id)
                }
            }
            var chunks: [[Audiobook]?] = []
            for await chunk in group { chunks.append(chunk) }
            return chunks
        }
        let succeeded = results.compactMap { $0 }
        if !libraries.isEmpty && succeeded.isEmpty {
            loadFailed = true
            return
        }
        loadFailed = false
        let books = succeeded.flatMap { $0 }
        guard !books.isEmpty else { sections = []; return }
        for book in books { app.audiobooks[book.id] = book }
        let recentBooks = books.sorted {
            let a = $0.parts.compactMap(\.dateCreated).max() ?? .distantPast
            let b = $1.parts.compactMap(\.dateCreated).max() ?? .distantPast
            return a > b
        }

        var out: [BrowseSection] = []
        let listening = books.filter { $0.resumePosition != nil && !$0.isFinished }
        let hours = Int(books.reduce(0) { $0 + $1.duration } / 3600)
        let nextLede = "\(books.count) book\(books.count == 1 ? "" : "s"), \(hours > 0 ? "\(hours) hours of listening" : "under an hour of listening")" + (listening.isEmpty ? "." : " — \(listening.count) in progress.")
        if !listening.isEmpty { out.append(BrowseSection(id: "listening", title: "Still listening", items: listening.map(\.card), style: .square, subtitle: listening.first.map { "Back to \($0.title)." })) }
        if !recentBooks.isEmpty { out.append(BrowseSection(id: "recent", title: "Recently added", items: Array(recentBooks.prefix(20)).map(\.card), style: .square, subtitle: recentBooks.first.map { "Most recently, \($0.title)." })) }
        out.append(BrowseSection(id: "all", title: "All audiobooks", items: books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.card), style: .square, subtitle: "A to Z."))
        // Authors with several books get a row each.
        let byAuthor = Dictionary(grouping: books.filter { $0.author != nil }, by: { $0.author! })
        for (author, theirs) in byAuthor.filter({ $0.value.count >= 2 }).sorted(by: { $0.value.count > $1.value.count }).prefix(6) {
            out.append(BrowseSection(id: "author-\(author)", title: "By \(author)", items: theirs.map(\.card), style: .square, subtitle: "\(theirs.count) of their books."))
        }
        lede = nextLede
        sections = out
        await ContentCache.shared.store(CachedBooks(sections: out, lede: nextLede), for: cacheKey)
    }
}

/// The audiobooks: what you're still listening to as a row, then a list —
/// recently added, all of them, each author with several — each opening
/// its books as covers.
struct AudiobookLibraryView: View {
    let libraries: [BaseItem]
    @Environment(AppModel.self) private var app
    @State private var model = AudiobookLibraryModel()
    @FocusState private var firstFocused: Bool

    var body: some View {
        let listening = model.sections.first { $0.id == "listening" }
        let discover = model.sections.filter { $0.id != "listening" }
        Page("Audiobooks", lede: model.lede) {
            if let player = app.audiobook { NowPlayingPill(player: player) { app.showsAudiobook = true } }
        } content: {
            if let listening {
                ShelfSection(section: listening, firstCardFocus: $firstFocused).equatable()
            }
            if model.loadFailed && model.sections.isEmpty {
                EmptyState("Can’t Load Audiobooks", symbol: "wifi.exclamationmark", message: "Couldn’t reach your server right now.") {
                    Pill("Try Again", systemImage: "arrow.clockwise", prominent: true, alwaysShowsTitle: true) {
                        guard let client = app.session?.client else { return }
                        Task { await model.load(libraries: libraries, client: client, app: app) }
                    }
                    .accessibilityIdentifier("audiobooks.retry")
                }
            } else {
                LineList(discover) { section in
                    DiscoverLine(section: section)
                        .modifier(FirstFocus(binding: listening == nil && section.id == discover.first?.id ? $firstFocused : nil))
                }
            }
        }
        .task {
            guard let client = app.session?.client else { return }
            await model.load(libraries: libraries, client: client, app: app)
        }
        .claimsLaunchFocus($firstFocused, ready: !model.sections.isEmpty, key: "books")
    }
}

/// "Now Playing: The Old Pier" — back to the player while browsing.
struct NowPlayingPill: View {
    let player: AudiobookPlayer
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(player.book.title).lineLimit(1)
            } icon: {
                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            }
            .font(.detailText.weight(.semibold))
        }
        .accessibilityIdentifier("audiobook.nowPlaying")
    }
}

// MARK: - Book

struct AudiobookDetailView: View {
    let bookId: String
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var book: Audiobook?
    @FocusState private var playFocused: Bool

    var body: some View {
        Page(nil) {
            if let book {
                Masthead(book.card, title: book.title, facts: facts(book)) {
                    if let author = book.author { Text(author).font(.sectionTitle).foregroundStyle(theme.secondaryText) }
                } actions: {
                    Pill(primaryTitle(book), systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) { app.listen(book) }
                        .focused($playFocused)
                        .accessibilityIdentifier("audiobook.play")
                    if book.resumePosition != nil {
                        Pill("Start Over", systemImage: "gobackward", alwaysShowsTitle: true) { app.listen(book, from: 0) }
                            .accessibilityIdentifier("audiobook.startOver")
                    }
                }
                if let overview = book.overview { TitleProse(overview) }
                if !book.chapters.isEmpty {
                    PageSection("Chapters", subtitle: "Select one to listen from there.") {
                        ChapterList(book: book, current: nil, scrolls: false) { app.listen(book, from: $0.start) }
                    }
                }
            } else {
                WaitingLines(8, single: true)
            }
        }
        .task {
            book = await app.audiobook(id: bookId)
            playFocused = true
        }
    }

    private func primaryTitle(_ book: Audiobook) -> String {
        if app.audiobook?.book.id == book.id { return "Now Playing" }
        return book.resumePosition != nil ? "Resume" : "Play"
    }

    private func facts(_ book: Audiobook) -> String {
        var parts = [hoursMinutes(book.duration)]
        if !book.chapters.isEmpty { parts.append("\(book.chapters.count) chapters") }
        if let t = book.resumePosition { parts.append("\(hoursMinutes(book.duration - t)) left") }
        if let year = book.year { parts.append(String(year)) }
        return Facts.join(parts)
    }
}

func hoursMinutes(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return "\(Int(seconds)) s" }
    return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
}

func clock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Chapters: title, start, length. Select one to listen from there.
struct ChapterList: View {
    let book: Audiobook
    let current: Int?
    /// In a box of its own (beside the cover); on a phone the page scrolls instead.
    var scrolls = true
    let select: (Audiobook.Chapter) -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focused: Int?

    var body: some View {
        Group {
            if scrolls {
                ScrollView { rows.padding(.vertical, Space.s) }
                    .tvScrollClipDisabled()
                    .frame(maxHeight: NowPlayingMetrics.chaptersHeight, alignment: .top)
                    .defaultFocus($focused, current ?? 0)
            } else {
                rows
            }
        }
        .task { if scrolls, let current { focused = current } }     // opened over the player: start on the chapter playing
    }

    private struct Entry: Identifiable { let id: Int; let chapter: Audiobook.Chapter }

    private var rows: some View {
        LineList(book.chapters.enumerated().map { Entry(id: $0.offset, chapter: $0.element) }, single: true) { entry in
            let range = book.chapterRange(entry.id)
            Line(entry.chapter.title, leading: entry.id == current ? .playing : .number("\(entry.id + 1)"), opens: false,
                 detail: Facts.join([clock(range.lowerBound), hoursMinutes(range.upperBound - range.lowerBound)]),
                 emphasised: entry.id == current) { select(entry.chapter) }
                .focused($focused, equals: entry.id)
                .accessibilityIdentifier("chapter.\(entry.id)")
        }
    }
}

// MARK: - Now Playing

struct AudiobookNowPlayingView: View {
    let player: AudiobookPlayer
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var showsChapters = false
    @FocusState private var focus: Control?

    enum Control: Hashable { case previous, back, playPause, forward, next, chapters }

    var body: some View {
        let book = player.book
        ZStack {
            Color.black.ignoresSafeArea()
            Artwork(item: book.card, kind: .poster, width: NowPlayingMetrics.bookCover)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(1.6)
                .opacity(Dim.trace)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            LinearGradient(colors: [.black.opacity(Dim.trace), .black.opacity(Dim.secondary)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            HStack(alignment: .center, spacing: NowPlayingMetrics.coverGap) {
                NowPlayingCover(book.card, size: NowPlayingMetrics.bookCover, playing: player.isPlaying)
                VStack(alignment: .leading, spacing: NowPlayingMetrics.blockGap) {
                    NowPlayingTitles(book.title, byline: book.author)
                    progress
                    transport
                    options
                }
                .frame(maxWidth: NowPlayingMetrics.column, alignment: .leading)
            }
            .padding(.horizontal, NowPlayingMetrics.margin)
            if showsChapters {
                chapterPanel.transition(.move(edge: .trailing).combined(with: .opacity))
            }
            status
        }
        .defaultFocus($focus, .playPause)
        .tvPlayPauseCommand { player.togglePlayPause() }
        .tvExitCommand {
            if showsChapters { showsChapters = false; focus = .chapters } else { app.showsAudiobook = false }
        }
        .animation(Motion.change, value: showsChapters)
    }

    private var progress: some View {
        let range = player.chapterRange
        let within = max(0, player.position - range.lowerBound)
        let length = max(1, range.upperBound - range.lowerBound)
        return VStack(alignment: .leading, spacing: Space.m) {
            if let chapter = player.chapter, let i = player.chapterIndex {
                Text("Chapter \(i + 1) of \(player.book.chapters.count) · \(chapter.title)")
                    .font(.lineTitle).foregroundStyle(theme.accent).lineLimit(1)
                    .accessibilityIdentifier("audiobook.chapter")
            }
            ProgressTrack(within / length)
            HStack {
                Text(clock(within))
                Spacer()
                Text("\(hoursMinutes(player.remainingAtSpeed)) left" + (player.rate == 1 ? "" : " at \(speedLabel(player.rate))"))
                    .foregroundStyle(.white.opacity(Dim.secondary))
                Spacer()
                Text("−" + clock(length - within))
            }
            .font(.detailText.monospacedDigit())
            .foregroundStyle(.white.opacity(Dim.secondary))
        }
    }

    private var transport: some View {
        HStack(spacing: NowPlayingMetrics.transportGap) {
            Pill("Previous Chapter", systemImage: "backward.end.fill", size: .small) { player.previousChapter() }
                .focused($focus, equals: .previous)
            Pill("Back 15 Seconds", systemImage: "gobackward.15") { player.skip(by: -15) }
                .focused($focus, equals: .back)
            Pill(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill", size: .large) { player.togglePlayPause() }
                .focused($focus, equals: .playPause)
                .accessibilityIdentifier("audiobook.playPause")
            Pill("Forward 30 Seconds", systemImage: "goforward.30") { player.skip(by: 30) }
                .focused($focus, equals: .forward)
                .accessibilityIdentifier("audiobook.forward")
            Pill("Next Chapter", systemImage: "forward.end.fill", size: .small) { player.nextChapter() }
                .focused($focus, equals: .next)
                .accessibilityIdentifier("audiobook.nextChapter")
        }
        // Full-width focus areas: pills are narrow at rest, and without this
        // Down from the right of one row finds nothing beneath it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvFocusSection()
    }

    private var options: some View {
        HStack(spacing: NowPlayingMetrics.optionGap) {
            Menu {
                ForEach(AudiobookPlayer.speeds, id: \.self) { speed in
                    Button { player.rate = speed } label: {
                        if speed == player.rate { Label(speedLabel(speed), systemImage: "checkmark") } else { Text(speedLabel(speed)) }
                    }
                }
            } label: {
                PillFace("Speed", detail: speedLabel(player.rate), size: .small, active: player.rate != 1) { PillSymbol("speedometer", size: .small) }
            }
            .buttonStyle(PillButtonStyle())
            .accessibilityIdentifier("audiobook.speed")
            Pill("Smart Speed", systemImage: player.smartSpeed ? "waveform.badge.minus" : "waveform", detail: smartSpeedDetail, size: .small, active: player.smartSpeed) {
                player.smartSpeed.toggle()
            }
            .accessibilityIdentifier("audiobook.smartSpeed")
            Menu {
                Button("Off") { app.sleepTimer.reset() }
                Button("End of Chapter") { app.sleepTimer.set(.endOfItem) }
                ForEach(SleepTimer.presets, id: \.self) { m in Button("\(m) Minutes") { app.sleepTimer.set(.minutes(m)) } }
            } label: {
                PillFace("Sleep Timer", detail: sleepDetail, size: .small, active: app.sleepTimer.isActive) {
                    PillSymbol(app.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz", size: .small)
                }
            }
            .buttonStyle(PillButtonStyle())
            if !player.book.chapters.isEmpty {
                Pill("Chapters", systemImage: "list.bullet", size: .small) { showsChapters = true }
                    .focused($focus, equals: .chapters)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvFocusSection()
    }

    private var smartSpeedDetail: String? {
        guard player.smartSpeed else { return "Off" }
        let saved = player.savedSeconds
        return saved < 60 ? "\(Int(saved)) s saved" : "\(Int(saved / 60)) min saved"
    }

    private var sleepDetail: String? {
        switch app.sleepTimer.mode {
        case .off: nil
        case .endOfItem: "End of chapter"
        case .minutes: app.sleepTimer.shortLabel
        }
    }



    private var chapterPanel: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Chapters").font(.lineTitle).foregroundStyle(.white).padding(.horizontal, NowPlayingMetrics.panelInset)
            ChapterList(book: player.book, current: player.chapterIndex) { chapter in
                player.seek(to: chapter.start)
                if !player.isPlaying { player.play() }
                showsChapters = false
                focus = .playPause
            }
            .environment(\.colorScheme, .dark)
        }
        .padding(NowPlayingMetrics.panelPadding)
        .frame(width: NowPlayingMetrics.panelWidth, alignment: .leading)
        .overVideoPanel(cornerRadius: Radius.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(NowPlayingMetrics.panelMargin)
        .tvFocusSection()
    }

    /// Buffering, errors — and invisible values UI tests read.
    private var status: some View {
        VStack {
            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.detailText).padding(Space.xl).overVideoPanel(cornerRadius: Radius.medium)
            } else if player.isBuffering {
                ProgressView().padding(Space.xl)      // ui-lint: allow state — buffering over the book's Now Playing
            }
            Spacer()
            HStack {
                Text(verbatim: String(Int(player.position * 1000))).accessibilityIdentifier("audiobook.position")
                Text(verbatim: String(Int(player.savedSeconds * 1000))).accessibilityIdentifier("audiobook.saved")
                Text(verbatim: player.isPlaying ? "playing" : "paused").accessibilityIdentifier("audiobook.state")
            }
            .foregroundStyle(.clear)
            .allowsHitTesting(false)
        }
        .padding(.top, Space.xxxl)
    }
}

func speedLabel(_ rate: Double) -> String {
    rate.formatted(.number.precision(.fractionLength(rate * 10 == (rate * 10).rounded() ? 1 : 2))) + "×"
}


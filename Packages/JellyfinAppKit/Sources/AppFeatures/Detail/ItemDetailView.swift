import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import Observation
import PlaybackCore
import SwiftUI

@MainActor
@Observable
final class DetailModel {
    var item: BaseItem
    private(set) var seasons: [BaseItem] = []
    private(set) var episodes: [BaseItem] = []
    var selectedSeason: String?
    private(set) var nextUp: BaseItem?
    private(set) var similar: [BaseItem] = []
    /// Trailers in the library beside it, and its extras (behind the
    /// scenes, deleted scenes…): most films have neither.
    private(set) var localTrailers: [BaseItem] = []
    private(set) var extras: [BaseItem] = []
    /// Trailers and extras asked for: until then the Trailer button would
    /// offer the link online even when the library has the trailer itself.
    private(set) var extrasLoaded = false
    /// Series page: the episode the header describes and Play plays — Next
    /// Up at first, then whichever episode card has focus.
    var selectedEpisode: BaseItem?

    init(item: BaseItem) { self.item = item }

    func load(client: JellyfinClient) async {
        // Instant paint: prefetched on focus, else last-known from disk.
        let hit = DetailPrefetcher.shared.freshItem(item.id)
        Metrics.shared.record("detail.prefetchHit", value: hit == nil ? 0 : 1)
        if let fresh = hit {
            item = fresh
        } else if let cached = await ContentCache.shared.value(BaseItem.self, for: DetailPrefetcher.cacheKey(item.id)) {
            item = cached
        }
        // Beside the page's own loading, not in its way.
        let opened = item.id
        async let extras = Self.extras(of: opened, client: client)
        await Perf.measure("detail.load", .detailLoad) {
            let id = item.id
            let similarId = item.kind == .episode ? (item.seriesId ?? id) : id
            async let full = try? client.item(id: id)
            async let similar = MetadataTraffic.asBackground { try? await client.similar(to: similarId) }
            // A deep link (or the Top Shelf) opens a stub of unknown kind:
            // the full item says whether it's a show.
            let knownSeries = item.kind == .series
            if knownSeries { await loadSeries(client: client) }
            if let full = await full {
                item = full
                DetailPrefetcher.shared.store(full)
            }
            if !knownSeries && item.kind == .series { await loadSeries(client: client) }
            // An episode opens in its show: that season, that episode in the
            // header — not a page of its own, out of context.
            if item.kind == .episode, let seriesId = item.seriesId, let series = try? await client.item(id: seriesId) {
                let episode = item
                TraceFile.write("detail", "episode \(episode.id) opens in \(seriesId), season \(episode.seasonId ?? "?")")
                selectedSeason = episode.seasonId
                selectedEpisode = episode
                item = series
                await loadSeries(client: client)
            }
            self.similar = await similar?.items ?? []
        }
        // An episode opened its show: the show's, not the episode's.
        (localTrailers, self.extras) = item.id == opened ? await extras : await Self.extras(of: item.id, client: client)
        extrasLoaded = true
    }

    private static func extras(of id: String, client: JellyfinClient) async -> ([BaseItem], [BaseItem]) {
        await MetadataTraffic.asBackground {
            async let trailers = try? client.localTrailers(itemId: id)
            async let features = try? client.specialFeatures(itemId: id)
            return (await trailers ?? [], Extras.shown(await features ?? []))
        }
    }

    /// The Trailer button's: the library's own, else (where links open) the server's link.
    var trailer: Trailer? {
        guard extrasLoaded, item.kind == .movie || item.kind == .series else { return nil }
        return Trailer.choose(local: localTrailers, remote: item.remoteTrailers, opensLinks: !Platform.isTV)
    }

    private func loadSeries(client: JellyfinClient) async {
        // Fetch seasons, Next Up, and episodes in parallel (episodes don't
        // depend on seasons/Next Up — saves a full remote RTT on every show).
        let asked = ContinuousClock.now
        let seriesId = item.id
        async let seasonsTask = try? client.seasons(seriesId: seriesId)
        async let nextTask = try? client.nextUp(limit: 1, seriesId: seriesId)
        async let episodesTask = try? client.episodes(seriesId: seriesId, seasonId: nil)

        self.seasons = await seasonsTask?.items ?? []
        nextUp = await nextTask?.items.first
        if selectedSeason == nil { selectedSeason = nextUp?.seasonId ?? self.seasons.first?.id }
        applyEpisodes(await episodesTask?.items ?? [], asked: asked)
    }

    /// Every season's episodes, in one row: the season bar follows along.
    func loadEpisodes(client: JellyfinClient) async {
        let asked = ContinuousClock.now
        let list = (try? await client.episodes(seriesId: item.id, seasonId: nil).items) ?? []
        applyEpisodes(list, asked: asked)
    }

    private func applyEpisodes(_ list: [BaseItem], asked: ContinuousClock.Instant) {
        episodes = list
        TraceFile.write("detail", "\(item.name ?? item.id): \(episodes.count) episodes in \(Int((ContinuousClock.now - asked) / .milliseconds(1))) ms")
        if let selectedEpisode, episodes.contains(where: { $0.id == selectedEpisode.id }) { return }
        let inSeason = episodes.filter { $0.seasonId == selectedSeason }
        selectedEpisode = episodes.first { $0.id == nextUp?.id } ?? inSeason.first { !$0.isPlayed } ?? inSeason.first ?? episodes.first
        if let season = selectedEpisode?.seasonId { selectedSeason = season }
    }

    func episodes(in season: String) -> [BaseItem] { episodes.filter { $0.seasonId == season } }

    /// What the big button plays: the item itself, or for a series the next
    /// unwatched episode.
    var playTarget: BaseItem? {
        item.kind == .series ? (selectedEpisode ?? nextUp ?? episodes.first) : (item.kind.isPlayable ? item : nil)
    }

    var badges: [String] { MediaSource.badges(item.mediaSources?.first) }
}

struct ItemDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.castLink) private var castLink
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var model: DetailModel
    @State private var showTracks = false
    /// Audio and subtitles chosen here before playing (this item only).
    @State private var tracks = TrackChoice()
    @FocusState private var playFocused: Bool
    /// Been here before (back from a page opened from this one): focus
    /// goes back where it was, not to Play at the top.
    @State private var arrived = false
    /// Focus was last on an episode: coming up into the action row goes to Play.
    @State private var fromEpisodes = false
    /// Which of the other actions has focus: the row animates as one when a
    /// pill opens to show its name (each pill only animates itself, and its
    /// neighbours jumped aside in a single frame).
    @FocusState private var actionFocus: String?
    /// The episode row's scroll position (a season picked jumps it).
    @State private var episodeScroll: String?
    /// A season jumped to: the row passing other seasons on its way doesn't move the bar.
    @State private var jumping: String?
    /// Initial scroll to `selectedEpisode` has run: ignore earlier `onVisible` frames on mount.
    @State private var syncedInitialScroll = false

    init(item: BaseItem) { _model = State(initialValue: DetailModel(item: item)) }

    private static var phone: Bool { Layout.device == .phone }

    var body: some View {
        // A stub of unknown kind (a deep link) that turns out to be a playlist.
        if model.item.kind == .playlist { PlaylistPage(playlist: model.item) } else { details }
    }

    private var details: some View {
        let item = model.item
        return Page(nil, backdrop: item) {
            header(item)
            if item.kind == .series && !model.seasons.isEmpty {
                episodesRow
            }
            if !model.extras.isEmpty {
                PageSection("Extras") {
                    CardRow(.wide, model.extras) { extra, width in
                        LandscapeCard(extra, width: width, kind: .still, caption: Extras.caption(extra)) { app.play(extra) }
                            .accessibilityIdentifier("extra.\(extra.id)")
                    }
                }
            }
            if let people = item.people, !people.isEmpty {
                CastShelf(people: Array(people.prefix(24)))
            }
            if !model.similar.isEmpty {
                PageSection("More Like This") {
                    CardRow(.poster, model.similar) { s, width in
                        PosterCard(s, width: width) { app.select(s, navigate: navigate) }
                            .contextMenu { ItemContextMenu(item: s) }
                    }
                }
            }
        }
        // Land on Play: it's what the user came here to press. With a
        // sidebarAdaptable TabView the sidebar otherwise keeps focus on a
        // deep-linked page — and Menu from the sidebar exits the app.
        .defaultFocus($playFocused, true, priority: .userInitiated)
        // The companion shows the page you're on (again once its details arrive).
        .onAppear { app.focusedItem = model.item }
        .onChange(of: model.item) { _, item in app.focusedItem = item }
        .task {
            // Programmatic focus is ignored until the view has joined the focus
            // hierarchy (after the push transition), and how long that takes
            // varies — so request it until it actually lands, up to ~1 s.
            // Off the TV a button only takes focus with keyboard navigation
            // on: ask once (it never landed, and the page waited that second
            // before loading).
            let first = !arrived
            arrived = true
            if !first {
                // Back from a recommendation, a person, an episode: tvOS puts
                // focus back on what opened it, and the page stays scrolled there.
            } else if Platform.isTV {
                for _ in 0..<20 where !playFocused {
                    playFocused = true
                    try? await Task.sleep(for: .milliseconds(50))
                }
            } else {
                playFocused = true
            }
            guard let client = app.session?.client else { return }
            await model.load(client: client)
            // After load: the real item kind is known (a deep-linked stub isn't).
            if app.settings.playThemeMusic, app.music == nil, app.audiobook == nil, model.item.kind != .movie || app.settings.themeMusicForMovies {
                Task { await ThemeMusic.shared.play(for: model.item, client: client, online: app.settings.onlineThemeFallback) }
            }
            if first, model.item.kind == .series { playFocused = true }   // button appears only after Next Up loads
        }
        // Back from the player (it covers the page, which never leaves), or
        // something changed on the server: where you are in it, again.
        .onChange(of: app.contentChanges) { _, _ in
            Task { if let client = app.session?.client { await model.load(client: client) } }
        }
        .onDisappear {
            ThemeMusic.shared.stop(owner: model.item.seriesId ?? model.item.id)
            if app.playback == nil { app.releasePrepared() }      // left without playing
        }
        .sheet(isPresented: $showTracks) {
            TrackPicker(item: item, choice: $tracks)
        }
    }

    @ViewBuilder
    private func header(_ item: BaseItem) -> some View {
        // A show's page keeps one header while its episode loads (a second
        // one swapped in took Play with it, and focus fell off).
        if item.kind == .series {
            seriesHeader(item, episode: model.selectedEpisode)
        } else {
            itemHeader(item)
        }
    }

    /// Series page: show identity up top (small), then the selected episode.
    private func seriesHeader(_ series: BaseItem, episode: BaseItem?) -> some View {
        TitleMasthead(series, small: true) {
            Group {
                if let episode {
                    TitleHeadline(Facts.join([episode.episodeLabel, episode.name]))
                    Facts(item: episodeMetadata(episode))
                    TitleProse(episode.overview, spoiler: episode.spoils(hidingSpoilers: app.settings.hideSpoilers), fixed: true)
                } else {
                    // Its place kept while the episodes load: Play doesn't move when they're in.
                    TitleHeadline(" ")
                    Facts(item: episodeMetadata(series)).hidden()
                    TitleProse(nil, fixed: true)
                }
            }
            .id(episode?.id ?? "loading")
            .transition(.opacity)
        } actions: {
            actionButtons(series)
        }
        .animation(Motion.change, value: episode?.id)
    }

    /// The episode line already names the episode; drop it from metadata.
    private func episodeMetadata(_ episode: BaseItem) -> BaseItem {
        var copy = episode
        copy.kind = .movie
        copy.genres = nil
        return copy
    }

    private func itemHeader(_ item: BaseItem) -> some View {
        TitleMasthead(item, eyebrow: item.kind == .episode ? item.seriesName : nil) {
            Facts(item: item)
            Badges(model.badges)
            if let tagline = item.taglines?.first { TitleHeadline(tagline) }
            if let overview = item.overview {
                TitleProse(overview, spoiler: item.spoils(hidingSpoilers: app.settings.hideSpoilers))
            }
        } actions: {
            actionButtons(item)
        }
    }

    /// Play first and biggest (on an iPhone a full-width button); then the
    /// few things done most — Restart, Queue, Background, Download — and
    /// the rest (Watched, Favourite, Audio and Subtitles) in More.
    @ViewBuilder
    private func actionButtons(_ item: BaseItem) -> some View {
        if Self.phone {
            VStack(alignment: .leading, spacing: Space.l) {
                if let target = model.playTarget { WidePlayButton(title: playLabel(target), target: target, focus: $playFocused) { start(target) } }
                // Bigger than the TV's, scaled: in a row that scrolls sideways if it has to.
                ScrollingControlRow { secondaryRow(item, size: .large) }
            }
            .environment(\.pillCaptions, true)
        } else {
            HStack(spacing: Space.xl) {
                // There from the start, focused, before a show's page knows
                // which episode it plays ("Play", then "Play S1 · E1"): it
                // used to appear once the episodes were in, focus going to
                // More first and jumping across when it did.
                let target = model.playTarget
                if target != nil || item.kind == .series {
                    // Saying what it plays unless you're on another of the row's
                    // buttons: "Play S1 · E1" reads as the page's point.
                    Pill(target.map(playLabel) ?? "Play", systemImage: castLink?.isConnected == true ? "play.tv.fill" : "play.fill",
                         prominent: true, alwaysShowsTitle: actionFocus == nil) {
                        if let target { start(target) }
                    }
                    .pillCaption(castLink?.connectedTo.map { "On \($0)" } ?? (target.map(app.hasResume) == true ? "Resume" : "Play"))
                    .focused($playFocused)
                    .onChange(of: playFocused) { _, focused in if focused, let target { app.prepare(target) } }
                    .onChange(of: target?.id) { _, _ in if playFocused, let target { app.prepare(target) } }
                    .accessibilityIdentifier("detail.play")
                }
                secondaryRow(item, size: .regular)
            }
            // Up from the episodes lands on Play, not on whichever button sat
            // above the episode you were on (Queue): a move follows the layout
            // (default focus only counts when focus resets), so it's sent on.
            .onChange(of: actionFocus) { was, now in
                if was == nil, now != nil, fromEpisodes { playFocused = true }
                fromEpisodes = false
            }
            .onChange(of: playFocused) { _, focused in if focused { fromEpisodes = false } }
            .animation(Motion.focus, value: actionFocus)
            .animation(Motion.focus, value: playFocused)
            .environment(\.pillCaptions, true)                   // touch and the Mac: what each button does
        }
    }

    private func secondaryRow(_ item: BaseItem, size: PillSize) -> some View {
        HStack(spacing: Self.phone ? Space.l : Space.xl) {
            if let target = model.playTarget {
                if app.hasResume(target) {
                    Pill("Start Over", systemImage: "gobackward", size: size) { start(target, resume: false) }
                        .pillCaption("Start Over")
                        .focused($actionFocus, equals: "restart")
                }
                Pill(app.queue.contains(target.id) ? "In Queue" : "Add to Queue", systemImage: app.queue.contains(target.id) ? "text.badge.checkmark" : "text.badge.plus",
                     size: size, active: app.queue.contains(target.id)) { app.toggleQueue(target) }
                    .pillCaption("Queue")
                    .focused($actionFocus, equals: "queue")
                    .accessibilityIdentifier("detail.queue")
            }
            if let trailer = model.trailer {
                Pill("Trailer", systemImage: "movieclapper", size: size) { play(trailer) }
                    .focused($actionFocus, equals: "trailer")
                    .accessibilityIdentifier("detail.trailer")
            }
            // Downloads (iPhone, iPad, Mac): a film or episode, or a show's season.
            if item.kind.isPlayable {
                DownloadPill(item: model.item, size: size)
                    .focused($actionFocus, equals: "download")
            } else if item.kind == .series, let season = model.selectedSeason {
                SeasonDownloadPill(seriesId: item.id, seasonId: season,
                                   seasonName: model.seasons.first { $0.id == season }?.name ?? "Season", episodes: model.episodes(in: season), size: size)
                    .focused($actionFocus, equals: "download")
            }
            if hasTrackChoices(item) {
                Pill(tracks.summary(in: item.mediaSources?.first) ?? "Audio & Subtitles", systemImage: "captions.bubble", size: size,
                     active: !tracks.isEmpty) { showTracks = true }
                    .pillCaption("Audio & Subtitles")
                    .focused($actionFocus, equals: "tracks")
                    .accessibilityIdentifier("detail.tracks")
            }
            moreMenu(item, size: size)
        }
    }

    /// More than one audio track, or any subtitles: something to choose.
    private func hasTrackChoices(_ item: BaseItem) -> Bool {
        item.kind.isPlayable && item.mediaSources?.first.map { $0.audioStreams.count > 1 || !$0.subtitleStreams.isEmpty } == true
    }

    /// Plays, with the tracks chosen here when it's this page's item.
    private func start(_ target: BaseItem, resume: Bool = true) {
        guard target.id == model.item.id, !tracks.isEmpty else { app.play(target, resume: resume); return }
        app.play(target, resume: resume, mediaSourceId: target.mediaSources?.first?.id, audioIndex: tracks.audio, subtitleIndex: tracks.subtitle)
    }

    /// Watched and Favourite.
    private func moreMenu(_ item: BaseItem, size: PillSize) -> some View {
        let played = app.isPlayed(model.item)
        let favorite = app.isFavorite(model.item)
        return Menu {
            Button(played ? "Mark Unwatched" : "Mark Watched", systemImage: played ? "checkmark.circle.fill" : "checkmark.circle") { toggleWatched() }
                .accessibilityIdentifier("detail.watched")
            Button(favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: favorite ? "heart.fill" : "heart") { toggleFavorite() }
                .accessibilityIdentifier("detail.favourite")
        } label: {
            PillFace("More", size: size, active: played || favorite) { PillSymbol("ellipsis", size: size) }
                .pillCaption("More")
        }
        .buttonStyle(PillButtonStyle())
        .menuIndicator(.hidden)
        .focused($actionFocus, equals: "more")
        .accessibilityLabel("More")
        .accessibilityIdentifier("detail.more")
    }

    /// One in the library plays here, from the start; one online opens in
    /// YouTube or the browser.
    private func play(_ trailer: Trailer) {
        switch trailer {
        case .local(let item): app.play(item, resume: false)
        case .remote(let url):
            TraceFile.write("detail", "trailer \(url.absoluteString)")
            openURL(url)
        }
    }

    private func playLabel(_ target: BaseItem) -> String {
        let resuming = app.hasResume(target)
        let prefix = resuming ? "Resume" : "Play"
        if model.item.kind == .series, let label = target.episodeLabel { return "\(prefix) \(label)" }
        if resuming, let pos = target.resumePosition, let total = target.runtime {
            let left = Int((total - pos).components.seconds / 60)
            return "\(prefix) · \(left)m left"
        }
        return prefix
    }

    /// The season bar (like the top nav) over one row of every episode:
    /// moving along the row moves the bar; picking a season jumps the row.
    private var episodesRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            TabStrip(model.seasons.map { TabStrip.Tab(id: $0.id, title: $0.name ?? "Season", identifier: "season.\($0.indexNumber ?? 0)") },
                     selected: model.selectedSeason) { id in
                model.selectedSeason = id
                if let first = model.episodes(in: id).first {
                    jumping = id
                    withAnimation(Motion.change) { episodeScroll = first.id }
                }
            }
            // Touch and the Mac: the first episode in view says which season
            // you're in (the TV says it by focus). A jump's passing seasons don't.
            CardRow(.wide, model.episodes, position: $episodeScroll, onVisible: { visible in
                guard !Platform.isTV, syncedInitialScroll, let first = visible.first, let ep = model.episodes.first(where: { $0.id == first }), let season = ep.seasonId else { return }
                if let target = jumping { if season == target { jumping = nil }; return }
                if season != model.selectedSeason { model.selectedSeason = season }
            }) { ep, width in
                LandscapeCard(ep, width: width, kind: .still) { app.play(ep) }
                    .contextMenu { ItemContextMenu(item: ep) }
                    .onFocused {
                        fromEpisodes = true
                        model.selectedEpisode = ep
                        if let season = ep.seasonId, season != model.selectedSeason { model.selectedSeason = season }
                    }
            }
            .onChange(of: model.episodes.map(\.id), initial: true) { _, ids in
                guard !ids.isEmpty else { return }
                if let ep = model.selectedEpisode {
                    if ep.seasonId != model.episodes.first?.seasonId { jumping = ep.seasonId }
                    episodeScroll = ep.id
                }
                syncedInitialScroll = true
            }
        }
    }

    private func toggleWatched() {
        let new = !app.isPlayed(model.item)
        model.item.userData = model.item.userData ?? UserItemData()
        model.item.userData?.played = new
        if new { model.item.userData?.playbackPositionTicks = 0 }
        app.setPlayed(model.item, new)
    }

    private func toggleFavorite() {
        let new = !app.isFavorite(model.item)
        model.item.userData = model.item.userData ?? UserItemData()
        model.item.userData?.isFavorite = new
        app.setFavorite(model.item, new)
    }
}

struct CastShelf: View {
    let people: [Person]
    @Environment(\.navigate) private var navigate

    /// A person in their place on the list (someone who directed and acted
    /// in it is listed twice).
    private struct Place: Identifiable {
        let id: Int
        let person: Person
    }

    var body: some View {
        PageSection("Cast & Crew") {
            CardRow(.portrait, people.enumerated().map { Place(id: $0.offset, person: $0.element) }) { place, _ in
                PersonCard(place.person) { navigate(.person(place.person)) }
                    .accessibilityIdentifier("person.\(place.person.id)")
            }
        }
    }
}

/// The audio and subtitles to start with, chosen on the page: nil is what
/// the file and Settings would pick; a subtitle of -1 is Off.
struct TrackChoice: Equatable {
    var audio: Int?
    var subtitle: Int?
    var isEmpty: Bool { audio == nil && subtitle == nil }

    /// "Japanese · English" — what was chosen, for the button.
    func summary(in source: MediaSource?) -> String? {
        guard !isEmpty, let source else { return nil }
        func name(_ s: MediaStream) -> String { s.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? s.displayTitle ?? "Track \(s.index)" }
        let a = audio.flatMap { i in source.audioStreams.first { $0.index == i } }.map(name)
        let s = subtitle == -1 ? "No Subtitles" : subtitle.flatMap { i in source.subtitleStreams.first { $0.index == i } }.map(name)
        return Facts.join([a, s])
    }
}

/// Audio and subtitles to start with: chosen here, then Play, Resume or
/// Start Over use them.
struct TrackPicker: View {
    let item: BaseItem
    @Binding var choice: TrackChoice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let source = item.mediaSources?.first
        NavigationStack {
            List {
                Section("Audio") {
                    ForEach(source?.audioStreams ?? [], id: \.index) { s in
                        row(s.displayTitle ?? s.codec ?? "Track \(s.index)", on: (choice.audio ?? source?.defaultAudioStreamIndex) == s.index) { choice.audio = s.index }
                    }
                }
                Section("Subtitles") {
                    row("Automatic", detail: "As in Settings", on: choice.subtitle == nil) { choice.subtitle = nil }
                    row("Off", on: choice.subtitle == -1) { choice.subtitle = -1 }
                    ForEach(source?.subtitleStreams ?? [], id: \.index) { s in
                        row(s.displayTitle ?? s.language ?? "Track \(s.index)", on: choice.subtitle == s.index) { choice.subtitle = s.index }
                    }
                }
                Section {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("tracks.done")
                }
            }
            .navigationTitle(item.name ?? "")
        }
    }

    private func row(_ title: String, detail: String? = nil, on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title)
                    if let detail { Text(detail).font(.labelText).foregroundStyle(.secondary) }
                }
                Spacer()
                if on { Image(systemName: "checkmark") }
            }
        }
    }
}


/// An iPhone's Play: the width of the page, and what it'll do —
/// "Resume · 42m left", or, connected to a TV, on which TV.
private struct WidePlayButton: View {
    let title: String
    let target: BaseItem
    var focus: FocusState<Bool>.Binding
    let play: () -> Void
    @Environment(\.castLink) private var cast
    @Environment(\.theme) private var theme

    var body: some View {
        let tv = cast?.connectedTo
        VStack(alignment: .leading, spacing: Space.s) {
            Button { play() } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: tv == nil ? "play.fill" : "play.tv.fill")
                    Text(tv.map { "\(title) on \($0)" } ?? title).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.lineTitle)
                .foregroundStyle(theme.colorScheme == .light ? .white : .black)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(theme.accent, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(PillButtonStyle())
            .focused(focus)
            .accessibilityIdentifier("detail.play")
            // This one, playing on the TV right now.
            if let playing = cast?.nowPlaying, playing.itemId == target.id, let on = cast?.watching {
                Label("\(playing.paused ? "Paused" : "Playing") on \(on) · \(CastLink.clock(playing.position)) of \(CastLink.clock(playing.duration))",
                      systemImage: "tv")
                    .font(.smallText.weight(.medium))
                    .foregroundStyle(theme.secondaryText)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("detail.onTV")
            }
        }
    }
}


extension MediaSource {
    /// "4K", "DOLBY VISION", "5.1", "CC": what the file is, for the detail page and the player.
    static func badges(_ source: MediaSource?) -> [String] {
        guard let source else { return [] }
        var out: [String] = []
        if let v = source.videoStream {
            if (v.width ?? 0) >= 3800 { out.append("4K") } else if (v.height ?? 0) >= 1000 { out.append("HD") }
            if v.isDolbyVision { out.append("DOLBY VISION") }
            else if v.videoRangeType == "HDR10Plus" { out.append("HDR10+") }
            else if v.videoRange == "HDR" { out.append(v.videoRangeType == "HLG" ? "HLG" : "HDR10") }
        }
        if let a = source.audioStreams.first(where: { $0.isDefault == true }) ?? source.audioStreams.first {
            if a.isAtmos { out.append("DOLBY ATMOS") }
            else if (a.profile ?? "").contains("DTS:X") || a.audioSpatialFormat == "DTSX" { out.append("DTS:X") }
            if let ch = a.channels, ch > 2 { out.append(ch >= 8 ? "7.1" : ch >= 6 ? "5.1" : "\(ch)CH") }
        }
        if !source.subtitleStreams.isEmpty { out.append("CC") }
        return out
    }
}

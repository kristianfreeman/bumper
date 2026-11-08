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
            async let similar = try? client.similar(to: similarId)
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
        async let trailers = try? client.localTrailers(itemId: id)
        async let features = try? client.specialFeatures(itemId: id)
        return (await trailers ?? [], Extras.shown(await features ?? []))
    }

    /// The Trailer button's: the library's own, else (where links open) the server's link.
    var trailer: Trailer? {
        guard extrasLoaded, item.kind == .movie || item.kind == .series else { return nil }
        return Trailer.choose(local: localTrailers, remote: item.remoteTrailers, opensLinks: !Platform.isTV)
    }

    private func loadSeries(client: JellyfinClient) async {
        async let seasons = try? client.seasons(seriesId: item.id)
        async let next = try? client.nextUp(limit: 1, seriesId: item.id)
        self.seasons = await seasons?.items ?? []
        nextUp = await next?.items.first
        if selectedSeason == nil { selectedSeason = nextUp?.seasonId ?? self.seasons.first?.id }
        await loadEpisodes(client: client)
    }

    /// Every season's episodes, in one row: the season bar follows along.
    func loadEpisodes(client: JellyfinClient) async {
        let asked = ContinuousClock.now
        episodes = (try? await client.episodes(seriesId: item.id, seasonId: nil).items) ?? []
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

    init(item: BaseItem) { _model = State(initialValue: DetailModel(item: item)) }

    /// How tall the header is at least, its content at the bottom: on the
    /// TV, Mac and iPad over the page's backdrop; an iPhone has the backdrop
    /// as a band above it instead (`DetailHero`), and no room to spare.
    private static let headerHeight: CGFloat = switch Layout.device { case .tv: 760; case .mac: 480; case .pad: 560; case .phone: 0 }
    private static var phone: Bool { Layout.device == .phone }

    var body: some View {
        // A stub of unknown kind (a deep link) that turns out to be a playlist.
        if model.item.kind == .playlist { PlaylistPage(playlist: model.item) } else { details }
    }

    private var details: some View {
        let item = model.item
        return ZStack(alignment: .topLeading) {
            if Self.phone { theme.backgroundGradient.ignoresSafeArea() } else { FocusBackdrop(item) }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Layout.shelfSpacing) {
                    VStack(alignment: .leading, spacing: 0) {
                        if Self.phone { DetailHero(item: item).padding(.bottom, -72) }    // the title sits on the art's fade
                        header(item)
                            .frame(minHeight: Self.headerHeight, alignment: .bottomLeading)
                            .padding(.horizontal, Layout.horizontalMargin)
                    }
                    .tvFocusSection()

                    if item.kind == .series && !model.seasons.isEmpty {
                        episodesRow
                    }
                    if !model.extras.isEmpty {
                        Shelf("Extras", items: model.extras, style: .landscape) { extra in
                            LandscapeCard(extra, kind: .still, caption: Extras.caption(extra)) { app.play(extra) }
                                .accessibilityIdentifier("extra.\(extra.id)")
                        }
                    }
                    if let people = item.people, !people.isEmpty {
                        CastShelf(people: Array(people.prefix(24)))
                    }
                    if !model.similar.isEmpty {
                        Shelf("More Like This", items: model.similar) { s in
                            PosterCard(s) { app.select(s, navigate: navigate) }
                                .contextMenu { ItemContextMenu(item: s) }
                        }
                    }
                }
                .padding(.bottom, 80)
            }
            .tvScrollClipDisabled()
            .ignoresSafeArea(.container, edges: Self.phone ? .top : [])      // the art runs up under the status bar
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
        .hidesNavigationBar()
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
        VStack(alignment: .leading, spacing: Self.phone ? 12 : 18) {
            TitleArt(item: series, small: true)
            VStack(alignment: .leading, spacing: 10) {
                if let episode {
                    Text([episode.episodeLabel, episode.name].compactMap { $0 }.joined(separator: " · "))
                        .font(Self.phone ? .headline : .title3.weight(.semibold)).foregroundStyle(theme.primaryText).lineLimit(1)
                    MetadataLine(item: episodeMetadata(episode))
                    Text(episode.overview ?? "")
                        .font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(3)
                        .spoilerBlur(episode.spoils(hidingSpoilers: app.settings.hideSpoilers), revealable: true)
                        .frame(maxWidth: 1100, minHeight: Self.phone ? 0 : 90, alignment: .topLeading)   // fixed height: focus moves don't shift the buttons
                } else {
                    // Its place kept while the episodes load: Play doesn't move when they're in.
                    Text(" ").font(Self.phone ? .headline : .title3.weight(.semibold))
                    MetadataLine(item: episodeMetadata(series)).hidden()
                    Color.clear.frame(height: Self.phone ? 0 : 90)
                }
            }
            .id(episode?.id ?? "loading")
            .transition(.opacity)
            actionButtons(series)
        }
        .animation(.easeOut(duration: 0.15), value: episode?.id)
    }

    /// The episode line already names the episode; drop it from metadata.
    private func episodeMetadata(_ episode: BaseItem) -> BaseItem {
        var copy = episode
        copy.kind = .movie
        copy.genres = nil
        return copy
    }

    @ViewBuilder
    private func itemHeader(_ item: BaseItem) -> some View {
        VStack(alignment: .leading, spacing: Self.phone ? 12 : 22) {
            if item.kind == .episode, let series = item.seriesName {
                Text(series).font(.title3).foregroundStyle(theme.secondaryText)
            }
            TitleArt(item: item, small: false)
            MetadataLine(item: item)
            if !model.badges.isEmpty {
                HStack(spacing: 10) { ForEach(model.badges, id: \.self) { Badge($0) } }
            }
            if let tagline = item.taglines?.first {
                Text(tagline).font(.headline).foregroundStyle(theme.primaryText)
            }
            if let overview = item.overview {
                Text(overview).font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(Self.phone ? 3 : 4).frame(maxWidth: 1100, alignment: .leading)
                    .spoilerBlur(item.spoils(hidingSpoilers: app.settings.hideSpoilers), revealable: true)
            }
            actionButtons(item)
        }
    }

    /// Play first and biggest (on an iPhone a full-width button); then the
    /// few things done most — Restart, Queue, Background, Download — and
    /// the rest (Watched, Favourite, Audio and Subtitles) in More.
    @ViewBuilder
    private func actionButtons(_ item: BaseItem) -> some View {
        if Self.phone {
            VStack(alignment: .leading, spacing: 16) {
                if let target = model.playTarget { WidePlayButton(title: playLabel(target), target: target, focus: $playFocused) { start(target) } }
                // Bigger than the TV's, scaled: in a row that scrolls sideways if it has to.
                ScrollView(.horizontal, showsIndicators: false) { secondaryRow(item, size: .large) }
                    .scrollClipDisabled()
            }
            .padding(.top, 6)
            .environment(\.pillCaptions, true)
        } else {
            HStack(spacing: 22) {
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
                    .pillCaption(castLink?.connectedTo.map { "On \($0)" } ?? (target?.resumePosition != nil ? "Resume" : "Play"))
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
            .animation(.spring(duration: 0.3, bounce: 0.2), value: actionFocus)
            .animation(.spring(duration: 0.3, bounce: 0.2), value: playFocused)
            .padding(.top, 8)
            .environment(\.pillCaptions, true)                   // touch and the Mac: what each button does
        }
    }

    private func secondaryRow(_ item: BaseItem, size: PillSize) -> some View {
        HStack(spacing: Self.phone ? 16 : 22) {
            if let target = model.playTarget {
                if target.resumePosition != nil {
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
        Menu {
            Button(model.item.isPlayed ? "Mark Unwatched" : "Mark Watched", systemImage: model.item.isPlayed ? "checkmark.circle.fill" : "checkmark.circle") { toggleWatched() }
                .accessibilityIdentifier("detail.watched")
            Button(model.item.isFavorite ? "Remove from Favourites" : "Add to Favourites", systemImage: model.item.isFavorite ? "heart.fill" : "heart") { toggleFavorite() }
                .accessibilityIdentifier("detail.favourite")
        } label: {
            PillFace("More", size: size, active: model.item.isPlayed || model.item.isFavorite) { PillSymbol("ellipsis", size: size) }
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
        let prefix = target.resumePosition != nil ? "Resume" : "Play"
        if model.item.kind == .series, let label = target.episodeLabel { return "\(prefix) \(label)" }
        if let pos = target.resumePosition, let total = target.runtime {
            let left = Int((total - pos).components.seconds / 60)
            return "\(prefix) · \(left)m left"
        }
        return prefix
    }

    /// The season bar (like the top nav) over one row of every episode:
    /// moving along the row moves the bar; picking a season jumps the row.
    private var episodesRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            SeasonBar(seasons: model.seasons, selected: model.selectedSeason) { season in
                model.selectedSeason = season.id
                if let first = model.episodes(in: season.id).first {
                    jumping = season.id
                    withAnimation(.smooth(duration: 0.4)) { episodeScroll = first.id }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                    ForEach(model.episodes) { ep in
                        LandscapeCard(ep, kind: .still) { app.play(ep) }
                            .contextMenu { ItemContextMenu(item: ep) }
                            .onFocused {
                                fromEpisodes = true
                                model.selectedEpisode = ep
                                if let season = ep.seasonId, season != model.selectedSeason { model.selectedSeason = season }
                            }
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 28)
            }
            .rowInMargins()                                   // a jump lands inside the margin
            .scrollPosition(id: $episodeScroll, anchor: .leading)
            .scrollIndicators(.hidden)
            // Touch and the Mac: the first episode in view says which season
            // you're in (the TV says it by focus). A jump's passing seasons don't.
            .onScrollTargetVisibilityChange(idType: BaseItem.ID.self, threshold: 0.6) { visible in
                guard !Platform.isTV, let first = visible.first, let ep = model.episodes.first(where: { $0.id == first }), let season = ep.seasonId else { return }
                if let target = jumping { if season == target { jumping = nil }; return }
                if season != model.selectedSeason { model.selectedSeason = season }
            }
            .onChange(of: model.episodes.map(\.id)) { _, _ in episodeScroll = model.selectedEpisode?.id }
            .tvFocusSection()
        }
    }

    private func toggleWatched() {
        let new = !model.item.isPlayed
        model.item.userData = model.item.userData ?? UserItemData()
        model.item.userData?.played = new
        app.setPlayed(model.item, new)
    }

    private func toggleFavorite() {
        guard let client = app.session?.client else { return }
        let new = !model.item.isFavorite
        model.item.userData = model.item.userData ?? UserItemData()
        model.item.userData?.isFavorite = new
        Task { try? await client.setFavorite(new, itemId: model.item.id) }
    }
}

struct CastShelf: View {
    let people: [Person]
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Cast & Crew").font(.headline).foregroundStyle(theme.secondaryText).padding(.horizontal, Layout.horizontalMargin)
            ScrollView(.horizontal) {
                LazyHStack(spacing: Layout.cardSpacing) {
                    // By place: someone who directed and acted in it is listed twice.
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        PersonCard(person) { navigate(.person(person)) }
                            .accessibilityIdentifier("person.\(person.id)")
                    }
                }
                .padding(.vertical, 28)
            }
            .rowInMargins()
            .scrollIndicators(.hidden)
        }
        .tvFocusSection()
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
        return [a, s].compactMap { $0 }.joined(separator: " · ")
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if on { Image(systemName: "checkmark") }
            }
        }
    }
}

/// The title as the show's logo where there is one, else in type — sized
/// to the page: never wider than it, so nothing lays out past the screen's
/// edge while the image arrives.
private struct TitleArt: View {
    let item: BaseItem
    /// A series page's: smaller, above the episode it describes.
    let small: Bool
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    private var box: CGSize {
        let tv = small ? CGSize(width: 440, height: 130) : CGSize(width: 640, height: 200)
        let scale: CGFloat = switch Layout.device { case .tv: 1; case .mac: 0.7; case .pad: 0.75; case .phone: 0.55 }
        let width = min((tv.width * scale).rounded(), (pageWidth * 0.8).rounded())
        return CGSize(width: width, height: (tv.height * scale).rounded())
    }

    private var fontSize: CGFloat {
        let tv: CGFloat = small ? 52 : 72
        return switch Layout.device { case .tv: tv; case .mac: tv * 0.62; case .pad: tv * 0.66; case .phone: small ? 24 : 30 }
    }

    var body: some View {
        if ArtworkSource.resolve(item, .logo) != nil && item.kind != .episode {
            Artwork(item: item, kind: .logo, width: box.width, contentMode: .fit)
                .frame(width: box.width, height: box.height, alignment: .bottomLeading)
        } else {
            Text(item.name ?? "")
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(theme.primaryText)
                .lineLimit(small ? 1 : 2)
                .minimumScaleFactor(0.8)
        }
    }
}

/// An iPhone's backdrop: a band of the art across the top (under the
/// status bar) that fades into the page, instead of the whole screen.
private struct DetailHero: View {
    let item: BaseItem
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    var body: some View {
        let width = pageWidth + 2 * Layout.horizontalMargin
        let height = (width * 0.8).rounded()
        Artwork(item: item, kind: .backdrop, width: width)
            .frame(width: width, height: height)
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: theme.backgroundTop.opacity(0.35), location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: theme.backgroundTop.opacity(0.6), location: 0.62),
                    .init(color: theme.backgroundTop, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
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
        VStack(alignment: .leading, spacing: 8) {
            Button { play() } label: {
                HStack(spacing: 10) {
                    Image(systemName: tv == nil ? "play.fill" : "play.tv.fill")
                    Text(tv.map { "\(title) on \($0)" } ?? title).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.headline)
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

/// The seasons, as the top nav shows its tabs: the season you're in lit,
/// focus (the TV) white.
struct SeasonBar: View {
    let seasons: [BaseItem]
    let selected: String?
    let pick: (BaseItem) -> Void
    @Environment(\.theme) private var theme

    /// The seasons in their capsule, as wide as they need; more than fit
    /// (35 seasons of a long-runner) scroll inside it, the capsule ending
    /// at the page's margin and the selected one kept in view.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs.padding(Platform.isTV ? 8 : 4)
                .background(theme.primaryText.opacity(0.08), in: .capsule)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    tabs.padding(Platform.isTV ? 8 : 4)
                }
                .scrollIndicators(.hidden)
                .background(theme.primaryText.opacity(0.08), in: .capsule)
                .clipShape(.capsule)
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
                .onChange(of: selected) { _, now in
                    guard let now else { return }
                    withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(now, anchor: .center) }
                }
            }
        }
        .padding(.vertical, Platform.isTV ? 12 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvFocusSection()
        .animation(.spring(duration: 0.3, bounce: 0.12), value: selected)
    }

    private var tabs: some View {
        HStack(spacing: Platform.isTV ? 6 : 2) {
            ForEach(seasons) { season in
                Button { pick(season) } label: { SeasonTab(title: season.name ?? "Season", selected: selected == season.id) }
                    .buttonStyle(PillButtonStyle())
                    .id(season.id)
                    .accessibilityIdentifier("season.\(season.indexNumber ?? 0)")
                    .accessibilityAddTraits(selected == season.id ? .isSelected : [])
            }
        }
    }
}

private struct SeasonTab: View {
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        Text(title)
            .font(Platform.isTV ? .callout.weight(.semibold) : .subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, Platform.isTV ? 28 : 14)
            .padding(.vertical, Platform.isTV ? 12 : 7)
            .foregroundStyle(focused ? Color.black : selected ? theme.primaryText : theme.secondaryText)
            .background {
                if focused { Capsule().fill(.white) } else if selected { Capsule().fill(theme.primaryText.opacity(0.16)) }
            }
            .scaleEffect(focused ? 1.06 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.15), value: focused)
            .contentShape(.capsule)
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

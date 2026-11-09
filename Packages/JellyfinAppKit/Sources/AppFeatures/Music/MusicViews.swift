import AppCore
import DesignSystem
import JellyfinAPI
import Observation
import SwiftUI

// MARK: - Library

@MainActor
@Observable
final class MusicLibraryModel {
    private(set) var sections: [BrowseSection] = []
    private(set) var lede: String?

    func load(library: BaseItem, client: JellyfinClient) async {
        let id = library.id
        func albums(_ sort: [String], _ order: ItemSortOrder = .ascending, limit: Int = 24, genre: String? = nil) -> ItemQuery {
            var q = ItemQuery(parentId: id, includeItemTypes: [.musicAlbum], sortBy: sort, sortOrder: order, limit: limit)
            if let genre { q.genres = [genre] }
            return q
        }
        async let recent = try? client.items(albums(["DateCreated", "SortName"], .descending))
        async let all = try? client.items(albums(["SortName"], limit: 60))
        async let artists = try? client.albumArtists(parentId: id, limit: 60)
        async let played = try? client.items({
            var q = ItemQuery(parentId: id, includeItemTypes: [.audio], sortBy: ["DatePlayed"], sortOrder: .descending, limit: 60)
            q.filters = ["IsPlayed"]
            return q
        }())
        async let genres = try? client.genres(parentId: id)
        let (recentPage, allPage, artistPage, playedPage, genrePage) = await (recent, all, artists, played, genres)

        var out: [BrowseSection] = []
        let name = library.name ?? "Music"
        // Albums played lately, from the songs played lately.
        let lately = Self.albums(of: playedPage?.items ?? [])
        if !lately.isEmpty {
            out.append(BrowseSection(id: "played", title: "Played recently", items: lately, style: .square, subtitle: lately.first?.name.map { "Last, \($0)." }))
        }
        if let recent = recentPage?.items, !recent.isEmpty {
            out.append(BrowseSection(id: "recent", title: "Recently added", items: recent, style: .square, subtitle: recent.first?.name.map { "Most recently, \($0)." }))
        }
        if let page = artistPage, !page.items.isEmpty {
            out.append(BrowseSection(id: "artists", title: "Artists", items: page.items, style: .square, subtitle: "A to Z.", total: page.totalRecordCount,
                                     musicGrid: page.totalRecordCount > page.items.count ? MusicGrid(title: "Artists", kind: .artists, libraryId: id) : nil))
        }
        if let page = allPage, !page.items.isEmpty {
            out.append(BrowseSection(id: "albums", title: "Albums", items: page.items, style: .square, subtitle: "A to Z.", total: page.totalRecordCount,
                                     musicGrid: page.totalRecordCount > page.items.count ? MusicGrid(title: "Albums", kind: .albums, libraryId: id) : nil))
        }
        // The biggest genres, a row each.
        let top = Array((genrePage?.items ?? []).prefix(5))
        let genreRows = await withTaskGroup(of: (Int, BrowseSection?).self) { group in
            for (i, genre) in top.enumerated() {
                guard let g = genre.name else { continue }
                group.addTask {
                    guard let page = try? await client.items(albums(["Random"], genre: g)), page.items.count >= 3 else { return (i, nil) }
                    return (i, BrowseSection(id: "genre-\(g)", title: g, items: page.items, style: .square, total: page.totalRecordCount,
                                             musicGrid: page.totalRecordCount > page.items.count ? MusicGrid(title: g, kind: .albums, libraryId: id, genre: g) : nil))
                }
            }
            var rows: [(Int, BrowseSection?)] = []
            for await row in group { rows.append(row) }
            return rows.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        out += genreRows
        let albumCount = allPage?.totalRecordCount ?? 0, artistCount = artistPage?.totalRecordCount ?? 0
        lede = albumCount == 0 ? "Nothing in \(name) yet." : "\(albumCount.formatted()) album\(albumCount == 1 ? "" : "s") by \(artistCount.formatted()) artist\(artistCount == 1 ? "" : "s")."
        sections = out
    }

    /// Each song's album, once, in the songs' order.
    static func albums(of songs: [BaseItem]) -> [BaseItem] {
        var seen: Set<String> = []
        return songs.compactMap { song in
            guard let id = song.albumId, seen.insert(id).inserted else { return nil }
            var album = BaseItem(id: id, name: song.album, kind: .musicAlbum)
            album.albumArtist = song.albumArtist
            if let tag = song.albumPrimaryImageTag { album.imageTags = ["Primary": tag] }
            return album
        }
    }
}

struct MusicLibraryView: View {
    let library: BaseItem
    @Environment(AppModel.self) private var app
    @State private var model = MusicLibraryModel()
    @State private var tracker = FocusTracker()
    @FocusState private var firstCardFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            TrackedBackdrop(tracker: tracker)
            CollectionList(sections: model.sections, firstCardFocus: $firstCardFocused) {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        PageHeader(library.name ?? "Music", lede: model.lede)
                        musicNowPlaying(app)
                    }
                    if !model.sections.isEmpty {
                        Pill("Shuffle All", systemImage: "shuffle", size: .small, alwaysShowsTitle: true) { shuffleAll() }
                            .accessibilityIdentifier("music.shuffleAll")
                            .padding(.top, Space.xs)
                    }
                }
                .padding(.top, Space.m)
            }
        }
        .environment(\.focusTracker, tracker)
        .task {
            guard let client = app.session?.client else { return }
            await model.load(library: library, client: client)
            tracker.seed(model.sections.first?.items.first)
        }
        .claimsLaunchFocus($firstCardFocused, ready: !model.sections.isEmpty, key: "music")
        .hidesNavigationBar()
    }

    /// 300 songs from anywhere in the library, in a random order.
    private func shuffleAll() {
        guard let client = app.session?.client else { return }
        Task {
            let q = ItemQuery(parentId: library.id, includeItemTypes: [.audio], sortBy: ["Random"], limit: 300)
            guard let songs = try? await client.items(q).items, !songs.isEmpty else { return }
            app.playMusic(songs, shuffled: true, from: library.name)
        }
    }
}

/// Every album or artist (in a genre), as a grid that loads as it scrolls.
struct MusicGridPage: View {
    let grid: MusicGrid
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme
    @State private var items: [BaseItem] = []
    @State private var total: Int?
    @State private var loading = false

    var body: some View {
        let columns = Layout.columns(width, minWidth: Layout.posterMin * 1.2, max: Layout.squareColumnsMax)
        let cardWidth = Layout.cardWidth(width, columns: columns)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                PageHeader(grid.title, lede: total.map { "\($0.formatted()) \(grid.kind == .albums ? ($0 == 1 ? "album" : "albums") : ($0 == 1 ? "artist" : "artists"))." })
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Layout.cardSpacing, alignment: .top), count: columns),
                          alignment: .leading, spacing: Layout.cardSpacing * 1.5) {
                    ForEach(items) { item in
                        SquareCard(item, subtitle: item.kind == .musicArtist ? nil : item.albumArtist, progress: nil, width: cardWidth) {
                            app.openMusic(item, navigate: navigate)
                        }
                        .contextMenu { MusicContextMenu(item: item) }
                        .onAppear { if item.id == items.last?.id { Task { await loadMore() } } }
                    }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Space.xl)
        }
        .tvScrollClipDisabled()
        .task { await loadMore() }
        .hidesNavigationBar()
    }

    private func loadMore() async {
        guard !loading, let client = app.session?.client, total.map({ items.count < $0 }) ?? true else { return }
        loading = true
        defer { loading = false }
        let page: ItemsPage?
        switch grid.kind {
        case .artists:
            page = try? await client.albumArtists(parentId: grid.libraryId, limit: nil)       // one page: the server's list of names is light
        case .albums:
            var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [.musicAlbum], sortBy: ["SortName"], limit: 120)
            q.startIndex = items.count
            if let genre = grid.genre { q.genres = [genre] }
            page = try? await client.items(q)
        }
        guard let page else { return }
        items += page.items.filter { new in !items.contains { $0.id == new.id } }
        total = grid.kind == .artists ? items.count : page.totalRecordCount
    }
}

// MARK: - Album

struct AlbumPage: View {
    let album: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme
    @State private var details: BaseItem?
    @State private var songs: [BaseItem]?
    @FocusState private var playFocused: Bool

    private var shown: BaseItem { details ?? album }
    private var wide: Bool { width > 900 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                header
                if let songs {
                    SongList(songs: songs, numbered: true, albumArtist: shown.albumArtist) { i in
                        app.playMusic(songs, start: i, from: shown.name)
                    }
                    if let facts = footnote(songs) {
                        Text(facts).font(.smallText).foregroundStyle(theme.secondaryText)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Space.xl)
        }
        .tvScrollClipDisabled()
        .background(theme.backgroundGradient.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            musicNowPlaying(app).padding(.trailing, Layout.horizontalMargin).padding(.top, Space.m)
        }
        .task {
            guard let client = app.session?.client else { return }
            async let item = try? client.item(id: album.id, fields: [.overview, .genres, .childCount])
            async let list = try? client.songs(album: album.id)
            let (i, s) = await (item, list)
            details = i
            songs = s ?? []
            playFocused = true
        }
        .hidesNavigationBar()
    }

    @ViewBuilder private var header: some View {
        let cover = wide ? min(Size.cover, width * 0.32) : min(width * 0.72, Size.coverStacked)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: Space.xl)) : AnyLayout(VStackLayout(alignment: .center, spacing: Space.l))
        layout {
            CoverArt(shown, size: cover)
            VStack(alignment: wide ? .leading : .center, spacing: Space.s) {
                Text(shown.name ?? "").font(.pageTitleSmall).foregroundStyle(theme.primaryText)
                    .lineLimit(3).multilineTextAlignment(wide ? .leading : .center)
                if let artist = shown.albumArtist {
                    LinkText(artist) {
                        if let id = (shown.albumArtists ?? []).first?.id { navigate(.artist(BaseItem(id: id, name: artist, kind: .musicArtist))) }
                    }
                    .disabled(shown.albumArtists?.first?.id == nil)
                }
                if let line = factsLine { Text(line).font(.detailText).foregroundStyle(theme.secondaryText) }
                HStack(spacing: Space.m) {
                    Pill("Play", systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) {
                        if let songs { app.playMusic(songs, from: shown.name) }
                    }
                    .focused($playFocused)
                    .accessibilityIdentifier("album.play")
                    Pill("Shuffle", systemImage: "shuffle", alwaysShowsTitle: true) {
                        if let songs { app.playMusic(songs, shuffled: true, from: shown.name) }
                    }
                    .accessibilityIdentifier("album.shuffle")
                    Menu {
                        MusicContextMenu(item: shown, songs: songs)
                    } label: {
                        PillFace("More", size: .regular) { PillSymbol("ellipsis", size: .regular) }
                    }
                    .buttonStyle(PillButtonStyle())
                    .bareMenu()
                }
                .disabled(songs?.isEmpty ?? true)
                .padding(.top, Space.xs)
                .tvFocusSection()
            }
            .frame(maxWidth: wide ? .infinity : nil, alignment: wide ? .leading : .center)
        }
        .frame(maxWidth: .infinity)
    }

    private var factsLine: String? {
        var parts: [String] = []
        if let genre = shown.genres?.first { parts.append(genre) }
        if let year = shown.productionYear { parts.append(String(year)) }
        let line = parts.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    private func footnote(_ songs: [BaseItem]) -> String? {
        guard !songs.isEmpty else { return "No songs in this album." }
        let total = songs.reduce(0) { $0 + $1.seconds }
        return "\(songs.count) song\(songs.count == 1 ? "" : "s"), \(hoursMinutes(total))"
    }
}

// MARK: - Artist

struct ArtistPage: View {
    let artist: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme
    @State private var albums: [BaseItem]?
    @State private var top: [BaseItem] = []
    @State private var details: BaseItem?
    @FocusState private var playFocused: Bool

    private var shown: BaseItem { details ?? artist }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                header
                if !top.isEmpty {
                    VStack(alignment: .leading, spacing: RowHeader<EmptyView>.gap) {
                        RowHeader("Top songs", subtitle: "The ones you play most.")
                        SongList(songs: top, numbered: false, albumArtist: shown.name) { i in app.playMusic(top, start: i, from: shown.name) }
                    }
                }
                if let albums {
                    VStack(alignment: .leading, spacing: RowHeader<EmptyView>.gap) {
                        RowHeader("Albums", subtitle: albums.isEmpty ? "None in your library." : "Newest first.")
                        let columns = Layout.columns(width, minWidth: Layout.posterMin * 1.2, max: Layout.squareColumnsMax)
                        let cardWidth = Layout.cardWidth(width, columns: columns)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Layout.cardSpacing, alignment: .top), count: columns),
                                  alignment: .leading, spacing: Layout.cardSpacing * 1.5) {
                            ForEach(albums) { album in
                                SquareCard(album, subtitle: album.productionYear.map(String.init), progress: nil, width: cardWidth) { navigate(.album(album)) }
                                    .contextMenu { MusicContextMenu(item: album) }
                            }
                        }
                    }
                    .tvFocusSection()
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Space.xl)
        }
        .tvScrollClipDisabled()
        .background(theme.backgroundGradient.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            musicNowPlaying(app).padding(.trailing, Layout.horizontalMargin).padding(.top, Space.m)
        }
        .task {
            guard let client = app.session?.client else { return }
            async let item = try? client.item(id: artist.id, fields: [.overview, .genres])
            async let list = try? client.albums(artist: artist.id)
            async let most = try? client.topSongs(artist: artist.id)
            let (i, a, t) = await (item, list, most)
            details = i
            albums = a ?? []
            top = t ?? []
            playFocused = true
        }
        .hidesNavigationBar()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.xl) {
            CoverArt(shown, size: Size.portrait, shape: .circle)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(shown.name ?? "").font(.pageTitle).foregroundStyle(theme.primaryText).lineLimit(2)
                if let genres = shown.genres, !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " · ")).font(.detailText).foregroundStyle(theme.secondaryText)
                }
                HStack(spacing: Space.m) {
                    Pill("Play", systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) { play(shuffled: false) }
                        .focused($playFocused)
                        .accessibilityIdentifier("artist.play")
                    Pill("Shuffle", systemImage: "shuffle", alwaysShowsTitle: true) { play(shuffled: true) }
                }
                .padding(.top, Space.xs)
                .tvFocusSection()
            }
        }
    }

    private func play(shuffled: Bool) {
        guard let client = app.session?.client else { return }
        Task {
            guard let songs = try? await client.songs(artist: artist.id), !songs.isEmpty else { return }
            app.playMusic(songs, shuffled: shuffled, from: shown.name)
        }
    }
}

// MARK: - Songs

/// An album's songs, or an artist's top ones: Select plays from that song.
/// Discs get a heading when there's more than one.
struct SongList: View {
    let songs: [BaseItem]
    /// Track numbers (an album) or the album's cover (anything else).
    let numbered: Bool
    /// Artists are shown only where they're not this one.
    let albumArtist: String?
    let play: (Int) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        let discs = Set(songs.compactMap(\.parentIndexNumber)).count > 1
        LazyVStack(alignment: .leading, spacing: Space.xxs) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                if numbered, discs, song.parentIndexNumber != (i > 0 ? songs[i - 1].parentIndexNumber : nil) {
                    Text("Disc \(song.parentIndexNumber ?? 1)").font(.rowTitle).foregroundStyle(theme.secondaryText)
                        .padding(.top, i == 0 ? 0 : Space.l).padding(.bottom, Space.xs).padding(.horizontal, Space.m)
                }
                Button { play(i) } label: {
                    SongList.row(song, numbered: numbered, albumArtist: albumArtist, playing: app.music?.current?.id == song.id)
                }
                .buttonStyle(BareButtonStyle())
                .contextMenu { MusicContextMenu(item: song) }
                .accessibilityIdentifier("song.\(i)")
            }
        }
        .tvFocusSection()
    }

    /// A song: its number (an album) or its cover (anything else), or the
    /// speaker while it plays; the artists where they're not the album's
    /// (or the album, under a cover); a heart if it's a favourite; its length.
    static func row(_ song: BaseItem, numbered: Bool, albumArtist: String?, playing: Bool) -> some View {
        let lead: RowLead = playing ? .playing : numbered ? .number(song.indexNumber) : .artwork(song, .poster)
        let subtitle: String? = if let artists = song.artistLine, artists != albumArtist { artists } else if !numbered { song.album } else { nil }
        return KitRow(song.name ?? "", subtitle: subtitle, lead: lead, current: playing) {
            HStack(spacing: Space.s) {
                if song.isFavorite { Image(systemName: "heart.fill") }
                Text(clock(song.seconds))
            }
        }
    }
}

/// Hold (or right-click) a song, album or artist.
struct MusicContextMenu: View {
    let item: BaseItem
    /// Already loaded (an album's page): no second trip for them.
    var songs: [BaseItem]? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { with { app.playNext($0, from: item.name) } }
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { with { app.addToQueue($0, from: item.name) } }
        if item.kind != .musicArtist {
            Button("Shuffle", systemImage: "shuffle") { with { app.playMusic($0, shuffled: true, from: item.name) } }
        }
        if item.kind == .audio, item.albumId != nil {
            Button("Go to Album", systemImage: "square.stack") { app.openMusic(item, navigate: navigate) }
        }
        if item.kind != .musicArtist, let artist = (item.albumArtists ?? item.artistItems ?? []).first, let id = artist.id {
            Button("Go to Artist", systemImage: "music.microphone") { navigate(.artist(BaseItem(id: id, name: artist.name, kind: .musicArtist))) }
        }
        Button(item.isFavorite ? "Remove Favorite" : "Favorite", systemImage: item.isFavorite ? "heart.slash" : "heart") {
            guard let client = app.session?.client else { return }
            Task { try? await client.setFavorite(!item.isFavorite, itemId: item.id) }
        }
    }

    private func with(_ use: @escaping ([BaseItem]) -> Void) {
        if let songs { use(songs); return }
        guard let client = app.session?.client else { return }
        Task {
            guard let songs = try? await client.songs(for: item), !songs.isEmpty else { return }
            use(songs)
        }
    }
}

// MARK: - Playing, while browsing

/// The TV's way back to Now Playing from the music pages (elsewhere the mini
/// player is under every page).
@MainActor @ViewBuilder
func musicNowPlaying(_ app: AppModel) -> some View {
    if Platform.isTV, let player = app.music {
        NowPlayingChip(player.current?.name ?? "Now Playing", isPlaying: player.isPlaying) { app.showsMusic = true }
            .accessibilityIdentifier("music.nowPlaying")
    }
}

/// iPhone, iPad and Mac: the song playing, under every page. Tap it for Now Playing.
struct MiniPlayer: View {
    let player: MusicPlayer
    @Environment(AppModel.self) private var app

    var body: some View {
        PlayingBar(item: player.current, title: player.current?.name ?? "", subtitle: player.current?.artistLine, isPlaying: player.isPlaying,
                   identifier: "music.miniPlayer",
                   open: { app.showsMusic = true }, playPause: { player.togglePlayPause() }, next: { player.next() })
    }
}

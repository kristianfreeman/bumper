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
    private(set) var loadFailed = false

    nonisolated private struct CachedMusic: Codable, Sendable {
        let sections: [BrowseSection]
        let lede: String?
    }

    func load(library: BaseItem, client: JellyfinClient, downloads: DownloadStore? = nil) async {
        let id = library.id
        let cacheKey = "music-home-\(id)"
        if sections.isEmpty, let cached = await ContentCache.shared.value(CachedMusic.self, for: cacheKey) {
            sections = cached.sections
            lede = cached.lede
        }

        // Only what MusicLibraryView actually renders: 12 recently added albums
        // and the library's album/artist counts (limit: 0) for the lede.
        var recentQ = ItemQuery(parentId: id, includeItemTypes: [.musicAlbum], sortBy: ["DateCreated", "SortName"], sortOrder: .descending, limit: 12)
        recentQ.enableTotalRecordCount = false
        var albumCountQ = ItemQuery(parentId: id, includeItemTypes: [.musicAlbum], sortBy: [], limit: 0)
        albumCountQ.fields = []
        albumCountQ.imageTypes = []

        async let recent = try? client.items(recentQ)
        async let albumCount = MetadataTraffic.asBackground { try? await client.items(albumCountQ).totalRecordCount }
        async let artistCount = MetadataTraffic.asBackground { try? await client.albumArtists(parentId: id, limit: 0).totalRecordCount }
        let (recentPage, albumsTotal, artistsTotal) = await (recent, albumCount, artistCount)

        // If every server call failed, preserve any cached data and surface a
        // real error instead of overwriting cache with "Nothing in Music yet."
        if recentPage == nil && albumsTotal == nil {
            loadFailed = true
            return
        }
        loadFailed = false

        var out: [BrowseSection] = []
        let name = library.name ?? "Music"
        let saved = Self.albums(of: downloads?.songs ?? [])
        if !saved.isEmpty {
            out.append(BrowseSection(id: "downloaded", title: "Downloaded", items: saved, style: .square,
                                     subtitle: "\(saved.count) album\(saved.count == 1 ? "" : "s"), to play with no connection."))
        }
        if let recent = recentPage?.items, !recent.isEmpty {
            out.append(BrowseSection(id: "recent", title: "Recently added", items: recent, style: .square, subtitle: recent.first?.name.map { "Most recently, \($0)." }))
        }
        let nAlbums = albumsTotal ?? recentPage?.items.count ?? 0
        let nArtists = artistsTotal ?? 0
        let nextLede = nAlbums == 0 ? "Nothing in \(name) yet." : "\(nAlbums.formatted()) album\(nAlbums == 1 ? "" : "s") by \(nArtists.formatted()) artist\(nArtists == 1 ? "" : "s")."
        sections = out
        lede = nextLede
        await ContentCache.shared.store(CachedMusic(sections: out, lede: nextLede), for: cacheKey)
    }

    /// An album as its saved songs describe it: name, artist, year, genres
    /// and cover, with no server.
    static func album(of songs: [BaseItem]) -> BaseItem? {
        guard var album = albums(of: songs).first else { return nil }
        album.albumArtists = songs.first?.albumArtists
        album.productionYear = songs.compactMap(\.productionYear).first
        album.genres = songs.first(where: { !($0.genres ?? []).isEmpty })?.genres
        return album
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

/// A music library, Apple Music's way, on every device: where to go
/// (Artists, Albums, Songs, Genres, Downloaded) as lines, Shuffle All, then
/// what's new as covers.
struct MusicLibraryView: View {
    let library: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var model = MusicLibraryModel()
    @FocusState private var firstFocused: Bool

    /// The places in a music library.
    private struct Place: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let kind: MusicGrid.Kind
    }

    var body: some View {
        let recent = model.sections.first { $0.id == "recent" }?.items ?? []
        var places = [Place(id: "Artists", title: "Artists", symbol: "music.microphone", kind: .artists),
                      Place(id: "Albums", title: "Albums", symbol: "square.stack", kind: .albums),
                      Place(id: "Songs", title: "Songs", symbol: "music.note", kind: .songs),
                      Place(id: "Genres", title: "Genres", symbol: "guitars", kind: .genres)]
        if app.downloads?.songs.isEmpty == false {
            places.append(Place(id: "Downloaded", title: "Downloaded", symbol: "arrow.down.circle", kind: .downloaded))
        }
        return Page(library.name ?? "Music", lede: model.lede) {
            if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player) }
        } content: {
            LineList(places) { place in
                Line(place.title, leading: .symbol(place.symbol)) {
                    navigate(.musicGrid(MusicGrid(title: place.title, kind: place.kind, libraryId: library.id)))
                }
                .accessibilityIdentifier("music.row.\(place.title)")
                .modifier(FirstFocus(binding: place.id == places.first?.id ? $firstFocused : nil))
            }
            ControlRow {
                Pill("Shuffle All", systemImage: "shuffle", alwaysShowsTitle: true) { shuffleAll() }
                    .accessibilityIdentifier("music.shuffleAll")
            }
            if model.loadFailed && recent.isEmpty {
                EmptyState("Can’t Load \(library.name ?? "Music")", symbol: "wifi.exclamationmark", message: "Couldn’t reach your server right now.") {
                    Pill("Try Again", systemImage: "arrow.clockwise", prominent: true, alwaysShowsTitle: true) {
                        guard let client = app.session?.client else { return }
                        Task { await model.load(library: library, client: client, downloads: app.downloads) }
                    }
                    .accessibilityIdentifier("music.retry")
                }
            }
            if !recent.isEmpty {
                PageSection("Recently Added") {
                    CardGrid(.square, Array(recent.prefix(12))) { album, width in
                        SquareCard(album, subtitle: album.albumArtist, progress: nil, width: width) { app.openMusic(album, navigate: navigate) }
                            .contextMenu { MusicContextMenu(item: album) }
                    }
                }
            }
        }
        .task {
            guard let client = app.session?.client else { return }
            await model.load(library: library, client: client, downloads: app.downloads)
        }
        .claimsLaunchFocus($firstFocused, ready: true, key: "music")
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

/// Everything of one kind in a music library: artists and genres as lists,
/// albums as covers, songs as a track list. Loads as it scrolls.
struct MusicGridPage: View {
    let grid: MusicGrid
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var items: [BaseItem] = []
    @State private var total: Int?
    @State private var fullTotal: Int?
    @State private var startLetter: String?
    @State private var loading = false
    @FocusState private var focusedItem: String?

    private var isPaged: Bool { grid.kind == .albums || grid.kind == .songs }

    var body: some View {
        Page(grid.title, lede: (fullTotal ?? total).map { MusicLayout.count($0, grid.kind) }) {
            switch grid.kind {
            case .songs:
                SongList(songs: items, numbered: false, albumArtist: nil, onReachEnd: { Task { await loadMore() } },
                         focusedItem: Platform.isTV ? $focusedItem : nil) { i in
                    app.playMusic(items, start: i, from: grid.title)
                }
            case .genres:
                LineList(items) { genre in
                    let name = MusicGenre.name(genre.name ?? "") ?? ""
                    Line(name) { navigate(.musicGrid(MusicGrid(title: name, kind: .albums, libraryId: grid.libraryId, genre: genre.name))) }
                        .modifier(ItemFocus(binding: Platform.isTV ? $focusedItem : nil, id: genre.id))
                        .accessibilityIdentifier("music.row.\(name)")
                }
            case .artists:
                LineList(items) { artist in
                    Line(artist.name ?? "", leading: .picture(artist, round: true)) { app.openMusic(artist, navigate: navigate) }
                        .contextMenu { MusicContextMenu(item: artist) }
                        .modifier(ItemFocus(binding: Platform.isTV ? $focusedItem : nil, id: artist.id))
                        .accessibilityIdentifier("music.row.\(artist.name ?? "")")
                }
            case .albums, .downloaded:
                CardGrid(.square, items, onReachEnd: { Task { await loadMore() } }) { album, width in
                    SquareCard(album, subtitle: album.albumArtist, progress: nil, width: width) { app.openMusic(album, navigate: navigate) }
                        .contextMenu { MusicContextMenu(item: album) }
                        .modifier(ItemFocus(binding: Platform.isTV ? $focusedItem : nil, id: album.id))
                        .accessibilityIdentifier("album.\(album.id)")
                }
            }
            if items.isEmpty, total == nil {
                // What's coming, at its size.
                if grid.kind == .albums || grid.kind == .downloaded { WaitingCards(.square) } else { WaitingLines(12) }
            }
        }
        .letterIndex(
            grid.kind == .songs
                ? items.enumerated().map { (id: "\($0.offset)-\($0.element.id)", name: $0.element.name ?? "") }
                : items.map { (id: $0.id, name: $0.name ?? "") },
            complete: startLetter == nil && (total.map { items.count >= $0 } ?? false),
            activeLetter: startLetter,
            onJump: Platform.isTV ? { id in focusItem(id) } : nil
        ) { letter in
            await jump(to: letter)
        }
        .task { await loadMore() }
    }

    private func focusItem(_ id: String) {
        Task {
            for _ in 0..<8 where focusedItem != id {
                focusedItem = id
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    /// Jumps straight to `letter` in one request for paged music grids (albums, songs).
    private func jump(to letter: String) async {
        guard isPaged, let client = app.session?.client else { return }
        let target: String? = letter == "#" ? nil : letter
        startLetter = target
        loading = true
        defer { loading = false }
        var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [grid.kind == .songs ? .audio : .musicAlbum],
                          sortBy: ["SortName"], limit: grid.kind == .songs ? 200 : 120)
        q.startIndex = 0
        q.nameStartsWithOrGreater = target
        if grid.kind == .albums, let genre = grid.genre { q.genres = [genre] }
        guard let page = try? await client.items(q) else { return }
        items = page.items
        total = page.totalRecordCount
        if target == nil { fullTotal = page.totalRecordCount }
    }

    private func loadMore() async {
        guard !loading, let client = app.session?.client, total.map({ items.count < $0 }) ?? true else { return }
        loading = true
        defer { loading = false }
        let page: ItemsPage?
        switch grid.kind {
        case .artists:
            page = try? await client.albumArtists(parentId: grid.libraryId, limit: nil)       // one page: the server's list of names is light
        case .genres:
            page = (try? await client.genres(parentId: grid.libraryId)).map { p in
                ItemsPage(items: p.items.filter { MusicGenre.name($0.name ?? "") != nil }, totalRecordCount: 0)
            }
        case .songs:
            var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [.audio], sortBy: ["SortName"], limit: 200)
            q.startIndex = items.count
            q.nameStartsWithOrGreater = startLetter
            page = try? await client.items(q)
        case .downloaded:
            let albums = MusicLibraryModel.albums(of: app.downloads?.songs ?? [])
            page = ItemsPage(items: albums, totalRecordCount: albums.count)
        case .albums:
            var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [.musicAlbum], sortBy: ["SortName"], limit: 120)
            q.startIndex = items.count
            q.nameStartsWithOrGreater = startLetter
            if let genre = grid.genre { q.genres = [genre] }
            page = try? await client.items(q)
        }
        guard let page else { return }
        items += page.items.filter { new in !items.contains { $0.id == new.id } }
        total = grid.kind == .artists || grid.kind == .genres ? items.count : page.totalRecordCount
        if startLetter == nil { fullTotal = total }
    }
}

// MARK: - Album

struct AlbumPage: View {
    let album: BaseItem
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @State private var details: BaseItem?
    @State private var songs: [BaseItem]?
    @FocusState private var playFocused: Bool

    private var shown: BaseItem { details ?? album }

    var body: some View {
        Page(nil) {
            if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player) }
        } content: {
            Masthead(shown, facts: factsLine) {
                if let artist = shown.albumArtist {
                    Button {
                        if let id = (shown.albumArtists ?? []).first?.id { navigate(.artist(BaseItem(id: id, name: artist, kind: .musicArtist))) }
                    } label: {
                        Text(artist).font(.sectionTitle).foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.borderless)
                    .disabled(shown.albumArtists?.first?.id == nil)
                }
            } actions: {
                Pill("Play", systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) {
                    if let songs { app.playMusic(songs, from: shown.name) }
                }
                .focused($playFocused)
                .accessibilityIdentifier("album.play")
                Pill("Shuffle", systemImage: "shuffle", alwaysShowsTitle: true) {
                    if let songs { app.playMusic(songs, shuffled: true, from: shown.name) }
                }
                .accessibilityIdentifier("album.shuffle")
                if let songs { AlbumDownloadPill(name: shown.name ?? "This album", songs: songs) }
                Menu {
                    MusicContextMenu(item: shown, songs: songs)
                } label: {
                    PillFace("More", size: .regular) { PillSymbol("ellipsis", size: .regular) }
                }
                .buttonStyle(PillButtonStyle())
                .bareMenu()
            }
            .disabled(songs?.isEmpty ?? true)
            if let songs {
                SongList(songs: songs, numbered: true, albumArtist: shown.albumArtist) { i in
                    app.playMusic(songs, start: i, from: shown.name)
                }
                if let facts = footnote(songs) {
                    Text(facts).font(.smallText).foregroundStyle(theme.secondaryText)
                }
            } else {
                WaitingLines(8, single: true)
            }
        }
        .task {
            // Saved on this device: shown from there at once, needing nothing
            // from the server (which fills in what's not saved, when it's there).
            let saved = app.downloads?.songs(album: album.id) ?? []
            if !saved.isEmpty {
                songs = saved
                details = MusicLibraryModel.album(of: saved)
                playFocused = true
            }
            guard let client = app.session?.client else { return }
            async let item = try? client.item(id: album.id, fields: [.overview, .genres, .childCount])
            async let list = try? client.songs(album: album.id)
            let (i, s) = await (item, list)
            if let i { details = i }
            if let s, s.count > saved.count { songs = s } else if songs == nil { songs = s ?? [] }
            playFocused = true
        }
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
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.navigate) private var navigate
    @State private var albums: [BaseItem]?
    @State private var top: [BaseItem] = []
    @State private var details: BaseItem?
    @FocusState private var playFocused: Bool

    private var shown: BaseItem { details ?? artist }

    var body: some View {
        Page(nil) {
            if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player) }
        } content: {
            Masthead(shown, round: true, facts: Facts.line(Array(shown.genres?.prefix(3) ?? []))) {
                Pill("Play", systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) { play(shuffled: false) }
                    .focused($playFocused)
                    .accessibilityIdentifier("artist.play")
                Pill("Shuffle", systemImage: "shuffle", alwaysShowsTitle: true) { play(shuffled: true) }
            }
            if !top.isEmpty {
                // Five rows of them: one column, or two side by side.
                let shownTop = Array(top.prefix(5 * LineMetrics.columns(in: pageWidth)))
                PageSection("Top songs") {
                    SongList(songs: shownTop, numbered: false, albumArtist: shown.name) { i in app.playMusic(shownTop, start: i, from: shown.name) }
                }
            }
            if let albums {
                PageSection("Albums", subtitle: albums.isEmpty ? "None in your library." : "Newest first.") {
                    CardGrid(.square, albums) { album, width in
                        SquareCard(album, subtitle: album.productionYear.map(String.init), progress: nil, width: width) { navigate(.album(album)) }
                            .contextMenu { MusicContextMenu(item: album) }
                    }
                }
            } else {
                PageSection(nil) { WaitingLines(5) }
                WaitingCards(.square, count: 6)
            }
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
/// Discs get a heading when there's more than one. Each song is a `Line`.
struct SongList: View {
    let songs: [BaseItem]
    /// Track numbers (an album) or the album's cover (anything else).
    let numbered: Bool
    /// Artists are shown only where they're not this one.
    let albumArtist: String?
    var onReachEnd: (() -> Void)? = nil
    var focusedItem: FocusState<String?>.Binding? = nil
    let play: (Int) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    /// A line of the list: a song, or a disc's heading.
    private struct Entry: Identifiable {
        let id: String
        let index: Int
        let song: BaseItem?
        let disc: Int?
    }

    var body: some View {
        let discs = numbered && Set(songs.compactMap(\.parentIndexNumber)).count > 1
        var entries: [Entry] = []
        for (i, song) in songs.enumerated() {
            if discs, song.parentIndexNumber != (i > 0 ? songs[i - 1].parentIndexNumber : nil) {
                entries.append(Entry(id: "disc-\(song.parentIndexNumber ?? 1)", index: i, song: nil, disc: song.parentIndexNumber ?? 1))
            }
            entries.append(Entry(id: "\(i)-\(song.id)", index: i, song: song, disc: nil))
        }
        let lastID = entries.last?.id
        // An album reads down, disc by disc; any other list of songs fills
        // the page's width (two columns when there's room).
        return LineList(entries, single: numbered) { entry in
            if let disc = entry.disc {
                Text("Disc \(disc)").font(.sectionSubtitle.weight(.semibold)).foregroundStyle(theme.secondaryText)
                    .padding(.top, entry.index == 0 ? 0 : PageMetrics.headingGap)
            } else if let song = entry.song {
                line(song, index: entry.index)
                    .contextMenu { MusicContextMenu(item: song) }
                    .modifier(ItemFocus(binding: focusedItem, id: entry.id))
                    .accessibilityIdentifier("song.\(entry.index)")
                    .onAppear { if entry.id == lastID { onReachEnd?() } }
            }
        }
    }

    private func line(_ song: BaseItem, index: Int) -> some View {
        let playing = app.music?.current?.id == song.id
        let saved = app.downloads?.record(song.id)?.isDone == true
        let by = song.artistLine ?? albumArtist ?? ""
        // Always two lines, so rows line up: who it's by (and, away from its
        // album, which album).
        let second = numbered || (song.album ?? "").isEmpty ? (by.isEmpty ? " " : by) : (by.isEmpty ? song.album! : "\(by) · \(song.album!)")
        let leading: LineLeading = playing ? .playing : numbered ? .number(song.indexNumber.map(String.init) ?? "–") : .picture(song, round: false)
        var marks: [String] = []
        if app.isFavorite(song) { marks.append("heart.fill") }
        if saved { marks.append("arrow.down.circle.fill") }
        return Line(song.name ?? "", subtitle: second, leading: leading, opens: false, detail: clock(song.seconds), marks: marks, emphasised: playing) {
            play(index)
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
        if let store = app.downloads, let session = app.session, item.kind != .musicArtist {
            let ids = songs?.map(\.id) ?? [item.id]
            if item.kind == .audio ? store.record(item.id) == nil : store.summary(of: ids).total < ids.count || songs == nil {
                Button("Download", systemImage: "arrow.down.circle") {
                    with {
                        store.download($0, client: session.client, accountId: session.account.id)
                        keepCovers(of: $0, client: session.client)
                    }
                }
            }
        }
        let favorite = app.isFavorite(item)
        Button(favorite ? "Remove Favorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
            app.setFavorite(item, !favorite)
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

/// The TV's way back to Now Playing from the music pages.
struct MusicNowPlayingPill: View {
    let player: MusicPlayer
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.showsMusic = true } label: {
            Label {
                Text(player.current?.name ?? "Now Playing").lineLimit(1)
            } icon: {
                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            }
            .font(.detailText.weight(.semibold))
        }
        .accessibilityIdentifier("music.nowPlaying")
    }
}

/// iPhone, iPad and Mac: the song playing, under every page. Tap it for Now Playing.
struct MiniPlayer: View {
    let player: MusicPlayer
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Space.m) {
            Button { app.showsMusic = true } label: {
                HStack(spacing: Space.m) {
                    if let song = player.current {
                        Artwork(item: song, kind: .poster, width: 40)
                            .frame(width: 36, height: 36)
                            .clipShape(.rect(cornerRadius: Radius.small))
                    }
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(player.current?.name ?? "").font(.lineSubtitle.weight(.semibold)).lineLimit(1)
                        if let artist = player.current?.artistLine { Text(artist).font(.labelText).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.miniPlayer")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.symbol).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.symbol).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next")
        }
        .foregroundStyle(theme.primaryText)
        .padding(.horizontal, Space.l)
        .padding(.vertical, MiniPlayerMetrics.verticalInset)
        .modifier(MiniPlayerBackground())
    }
}

/// The Mac's bar has its own material; the iPhone's sits in the tab bar's accessory, which has one already.
private struct MiniPlayerBackground: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.background(.bar).overlay(alignment: .top) { Divider() }
        #else
        content
        #endif
    }
}

/// An artist: a portrait and a name, as people are (many fit a row).
struct ArtistCard: View {
    let artist: BaseItem
    let action: () -> Void

    var body: some View {
        PersonCard(Person(id: artist.id, name: artist.name, role: nil, primaryImageTag: artist.imageTags?["Primary"]), action: action)
            .accessibilityIdentifier("artist.\(artist.id)")
    }
}

/// Genre names as people read them. Tags written by old software keep ID3's
/// numbered genres ("13", "(13)"): those get their names; ones with no name
/// aren't shown.
enum MusicGenre {
    static func name(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "() ").union(.whitespaces))
        guard let n = Int(trimmed) else { return raw.isEmpty ? nil : raw }
        return n >= 0 && n < id3.count ? id3[n] : nil
    }

    static let id3 = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk",
        "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
        "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes",
        "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival", "Celtic", "Bluegrass",
        "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove",
        "Satire", "Slow Jam", "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle",
        "Duet", "Punk Rock", "Drum Solo", "A Cappella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass", "Club-House", "Hardcore",
        "Terror", "Indie", "BritPop", "Afro-Punk", "Polsk Punk", "Beat", "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover",
        "Contemporary Christian", "Christian Rock", "Merengue", "Salsa", "Thrash Metal", "Anime", "J-Pop", "Synthpop"]
}

// MARK: - Words

enum MusicLayout {
    static func count(_ n: Int, _ kind: MusicGrid.Kind) -> String {
        let (one, many) = switch kind {
        case .albums, .downloaded: ("album", "albums")
        case .artists: ("artist", "artists")
        case .songs: ("song", "songs")
        case .genres: ("genre", "genres")
        }
        return "\(n.formatted()) \(n == 1 ? one : many)."
    }
}

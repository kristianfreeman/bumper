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

    func load(library: BaseItem, client: JellyfinClient, downloads: DownloadStore? = nil) async {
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
        // What's on this device first: it plays anywhere, signal or not.
        let saved = Self.albums(of: downloads?.songs ?? [])
        if !saved.isEmpty {
            out.append(BrowseSection(id: "downloaded", title: "Downloaded", items: saved, style: .square,
                                     subtitle: "\(saved.count) album\(saved.count == 1 ? "" : "s"), to play with no connection."))
        }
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
                guard let g = genre.name, let title = MusicGenre.name(g) else { continue }
                group.addTask {
                    guard let page = try? await client.items(albums(["Random"], genre: g)), page.items.count >= 3 else { return (i, nil) }
                    return (i, BrowseSection(id: "genre-\(g)", title: title, items: page.items, style: .square, total: page.totalRecordCount,
                                             musicGrid: page.totalRecordCount > page.items.count ? MusicGrid(title: title, kind: .albums, libraryId: id, genre: g) : nil))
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

struct MusicLibraryView: View {
    let library: BaseItem
    @Environment(AppModel.self) private var app
    @State private var model = MusicLibraryModel()
    @State private var tracker = FocusTracker()
    @FocusState private var firstCardFocused: Bool

    @Environment(\.pageWidth) private var width

    var body: some View {
        Group {
            if MusicLayout.isList(width) {
                MusicLibraryList(library: library, model: model, shuffleAll: shuffleAll)
            } else {
                rows
            }
        }
        .task {
            guard let client = app.session?.client else { return }
            await model.load(library: library, client: client, downloads: app.downloads)
            tracker.seed(model.sections.first?.items.first)
        }
    }

    /// TV, iPad and Mac: rows of covers.
    private var rows: some View {
        ZStack(alignment: .top) {
            TrackedBackdrop(tracker: tracker)
            CollectionList(sections: model.sections, firstCardFocus: $firstCardFocused) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 24) {
                        Text(library.name ?? "Music").font(.system(size: Layout.pageTitle, weight: .bold)).foregroundStyle(.white)
                        Spacer()
                        if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player) }
                    }
                    if let lede = model.lede { Text(lede).font(.pageLede).foregroundStyle(.white.opacity(0.75)) }
                    if !model.sections.isEmpty {
                        Pill("Shuffle All", systemImage: "shuffle", size: .small, alwaysShowsTitle: true) { shuffleAll() }
                            .accessibilityIdentifier("music.shuffleAll")
                            .padding(.top, 8)
                    }
                }
                .padding(.top, 20)
            }
        }
        .environment(\.focusTracker, tracker)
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
        let artists = grid.kind == .artists
        let list = MusicLayout.isList(width)
        let columns = list ? MusicLayout.coverColumns(width)
            : artists ? Layout.columns(width, minWidth: Layout.castWidth + 20, max: 12)
            : Layout.columns(width, minWidth: Layout.posterMin * 1.2, max: Platform.isTV ? 6 : 8)
        let cardWidth = Layout.cardWidth(width, columns: columns)
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(grid.title).font(.system(size: Layout.pageTitle, weight: .bold)).foregroundStyle(theme.primaryText)
                    if let total { Text(MusicLayout.count(total, grid.kind)).font(.pageLede).foregroundStyle(theme.secondaryText) }
                }
                if grid.kind == .songs {
                    SongList(songs: items, numbered: false, albumArtist: nil) { i in app.playMusic(items, start: i, from: grid.title) }
                    if total.map({ items.count < $0 }) ?? false {
                        ProgressView().frame(maxWidth: .infinity).onAppear { Task { await loadMore() } }
                    }
                } else if grid.kind == .genres || (artists && list) {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            if grid.kind == .genres {
                                MusicListRow(title: MusicGenre.name(item.name ?? "") ?? "") {
                                    navigate(.musicGrid(MusicGrid(title: MusicGenre.name(item.name ?? "") ?? "", kind: .albums, libraryId: grid.libraryId, genre: item.name)))
                                }
                            } else {
                                MusicListRow(title: item.name ?? "", leading: { ArtistThumb(artist: item) }) { app.openMusic(item, navigate: navigate) }
                                    .contextMenu { MusicContextMenu(item: item) }
                            }
                        }
                    }
                } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Layout.cardSpacing, alignment: .top), count: columns),
                          alignment: .leading, spacing: Layout.cardSpacing * 1.5) {
                    ForEach(items) { item in
                        Group {
                            if item.kind == .musicArtist {
                                ArtistCard(artist: item) { app.openMusic(item, navigate: navigate) }
                            } else {
                                SquareCard(item, subtitle: item.albumArtist, progress: nil, width: cardWidth) { app.openMusic(item, navigate: navigate) }
                            }
                        }
                        .contextMenu { MusicContextMenu(item: item) }
                        .onAppear { if item.id == items.last?.id { Task { await loadMore() } } }
                    }
                }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Platform.isTV ? 60 : 20)
        }
        .tvScrollClipDisabled()
        .background(theme.backgroundGradient.ignoresSafeArea())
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
        case .genres:
            page = (try? await client.genres(parentId: grid.libraryId)).map { p in
                ItemsPage(items: p.items.filter { MusicGenre.name($0.name ?? "") != nil }, totalRecordCount: 0)
            }
        case .songs:
            var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [.audio], sortBy: ["SortName"], limit: 200)
            q.startIndex = items.count
            page = try? await client.items(q)
        case .downloaded:
            let albums = MusicLibraryModel.albums(of: app.downloads?.songs ?? [])
            page = ItemsPage(items: albums, totalRecordCount: albums.count)
        case .albums:
            var q = ItemQuery(parentId: grid.libraryId, includeItemTypes: [.musicAlbum], sortBy: ["SortName"], limit: 120)
            q.startIndex = items.count
            if let genre = grid.genre { q.genres = [genre] }
            page = try? await client.items(q)
        }
        guard let page else { return }
        items += page.items.filter { new in !items.contains { $0.id == new.id } }
        total = grid.kind == .artists || grid.kind == .genres ? items.count : page.totalRecordCount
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
            VStack(alignment: .leading, spacing: Platform.isTV ? 50 : 24) {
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
            .padding(.vertical, Platform.isTV ? 60 : 20)
        }
        .tvScrollClipDisabled()
        .background(theme.backgroundGradient.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player).padding(.trailing, Layout.horizontalMargin).padding(.top, 20) }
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
        .hidesNavigationBar()
    }

    @ViewBuilder private var header: some View {
        let cover = wide ? min(Platform.isTV ? 460 : 300, width * 0.32) : min(width * 0.72, 340)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: Platform.isTV ? 60 : 32)) : AnyLayout(VStackLayout(alignment: .center, spacing: 20))
        layout {
            Artwork(item: shown, kind: .poster, width: cover)
                .frame(width: cover, height: cover)
                .clipShape(.rect(cornerRadius: Platform.isTV ? 20 : 10))
                .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
            VStack(alignment: wide ? .leading : .center, spacing: Platform.isTV ? 14 : 8) {
                Text(shown.name ?? "").font(.system(size: Layout.pageTitleSmall, weight: .bold)).foregroundStyle(theme.primaryText)
                    .lineLimit(3).multilineTextAlignment(wide ? .leading : .center)
                if let artist = shown.albumArtist {
                    Button {
                        if let id = (shown.albumArtists ?? []).first?.id { navigate(.artist(BaseItem(id: id, name: artist, kind: .musicArtist))) }
                    } label: {
                        Text(artist).font(.title3.weight(.semibold)).foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.borderless)
                    .disabled(shown.albumArtists?.first?.id == nil)
                }
                if let line = factsLine { Text(line).font(.detailText).foregroundStyle(theme.secondaryText) }
                HStack(spacing: Platform.isTV ? 24 : 12) {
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
                .padding(.top, 8)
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
            VStack(alignment: .leading, spacing: Platform.isTV ? 60 : 28) {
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
                        let columns = Layout.columns(width, minWidth: Layout.posterMin * 1.2, max: Platform.isTV ? 6 : 8)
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
            .padding(.vertical, Platform.isTV ? 60 : 20)
        }
        .tvScrollClipDisabled()
        .background(theme.backgroundGradient.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            if Platform.isTV, let player = app.music { MusicNowPlayingPill(player: player).padding(.trailing, Layout.horizontalMargin).padding(.top, 20) }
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
        let size: CGFloat = Platform.isTV ? 260 : 140
        return HStack(alignment: .center, spacing: Platform.isTV ? 50 : 20) {
            Artwork(item: shown, kind: .poster, width: size)
                .frame(width: size, height: size)
                .clipShape(.circle)
                .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
            VStack(alignment: .leading, spacing: Platform.isTV ? 16 : 8) {
                Text(shown.name ?? "").font(.system(size: Layout.pageTitle, weight: .bold)).foregroundStyle(theme.primaryText).lineLimit(2)
                if let genres = shown.genres, !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " · ")).font(.detailText).foregroundStyle(theme.secondaryText)
                }
                HStack(spacing: Platform.isTV ? 24 : 12) {
                    Pill("Play", systemImage: "play.fill", prominent: true, alwaysShowsTitle: true) { play(shuffled: false) }
                        .focused($playFocused)
                        .accessibilityIdentifier("artist.play")
                    Pill("Shuffle", systemImage: "shuffle", alwaysShowsTitle: true) { play(shuffled: true) }
                }
                .padding(.top, 6)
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
        LazyVStack(alignment: .leading, spacing: Platform.isTV ? 6 : 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                if numbered, discs, song.parentIndexNumber != (i > 0 ? songs[i - 1].parentIndexNumber : nil) {
                    Text("Disc \(song.parentIndexNumber ?? 1)").font(.headline).foregroundStyle(theme.secondaryText)
                        .padding(.top, i == 0 ? 0 : 20).padding(.bottom, 6).padding(.horizontal, Platform.isTV ? 20 : 4)
                }
                Button { play(i) } label: {
                    SongRow(song: song, numbered: numbered, albumArtist: albumArtist, playing: app.music?.current?.id == song.id,
                            saved: app.downloads?.record(song.id)?.isDone == true)
                }
                .buttonStyle(BareButtonStyle())
                .contextMenu { MusicContextMenu(item: song) }
                .accessibilityIdentifier("song.\(i)")
            }
        }
        .tvFocusSection()
    }
}

struct SongRow: View {
    let song: BaseItem
    let numbered: Bool
    let albumArtist: String?
    let playing: Bool
    var saved = false
    @Environment(\.isFocused) private var focused

    private var secondLine: String {
        let by = song.artistLine ?? albumArtist ?? ""
        guard !numbered, let album = song.album, !album.isEmpty else { return by.isEmpty ? " " : by }
        return by.isEmpty ? album : "\(by) · \(album)"
    }
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Platform.isTV ? 24 : 12) {
            Group {
                if playing {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(focused ? .black : theme.accent)
                } else if numbered {
                    Text(song.indexNumber.map(String.init) ?? "–").monospacedDigit().foregroundStyle(focused ? .black.opacity(0.6) : theme.secondaryText)
                } else {
                    Artwork(item: song, kind: .poster, width: Platform.isTV ? 64 : 40)
                        .frame(width: Platform.isTV ? 64 : 40, height: Platform.isTV ? 64 : 40)
                        .clipShape(.rect(cornerRadius: 4))
                }
            }
            .frame(width: numbered || playing ? (Platform.isTV ? 44 : 28) : (Platform.isTV ? 64 : 40))
            VStack(alignment: .leading, spacing: 2) {
                Text(song.name ?? "").lineLimit(1).fontWeight(playing ? .semibold : .regular)
                // Always two lines, so rows line up: who it's by (and, away
                // from its album, which album).
                Text(secondLine).font(.smallText).lineLimit(1).foregroundStyle(focused ? .black.opacity(0.6) : theme.secondaryText)
            }
            Spacer(minLength: 12)
            if song.isFavorite { Image(systemName: "heart.fill").font(.smallText).foregroundStyle(focused ? .black : theme.accent) }
            if saved {
                Image(systemName: "arrow.down.circle.fill").font(.smallText).foregroundStyle(theme.secondaryText)
                    .accessibilityLabel("Downloaded")
            }
            Text(clock(song.seconds)).monospacedDigit().foregroundStyle(focused ? .black.opacity(0.6) : theme.secondaryText)
        }
        .font(.detailText)
        .foregroundStyle(focused ? .black : theme.primaryText)
        .padding(.horizontal, Platform.isTV ? 20 : 4)
        .padding(.vertical, Platform.isTV ? 14 : 10)
        .background {
            if Platform.isTV { RoundedRectangle(cornerRadius: 14).fill(focused ? Color.white : Color.white.opacity(0.04)) }
        }
        .overlay(alignment: .bottom) {
            if !Platform.isTV { Divider().opacity(0.5) }
        }
        .contentShape(.rect)
        .scaleEffect(focused ? 1.015 : 1)
        .animation(.spring(duration: 0.18), value: focused)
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
        HStack(spacing: 12) {
            Button { app.showsMusic = true } label: {
                HStack(spacing: 12) {
                    if let song = player.current {
                        Artwork(item: song, kind: .poster, width: 40)
                            .frame(width: 36, height: 36)
                            .clipShape(.rect(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(player.current?.name ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let artist = player.current?.artistLine { Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.miniPlayer")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next")
        }
        .foregroundStyle(theme.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, Platform.isMac ? 8 : 0)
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

// MARK: - Lists (iPhone, and narrow windows)

enum MusicLayout {
    /// Narrow pages read music as lists, as Apple Music does on a phone; the
    /// TV and wide pages keep rows of covers.
    static func isList(_ width: CGFloat) -> Bool { !Platform.isTV && width < 700 }

    /// Covers in a list page: two on a phone, more as the page widens (an
    /// unfolded phone), never bigger than about 190 pt.
    static func coverColumns(_ width: CGFloat) -> Int { max(2, Layout.columns(width, minWidth: 150, max: 6)) }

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

/// The music library on a phone: where to go (Artists, Albums, Songs,
/// Genres, Downloaded), then what's new, two covers to a row.
struct MusicLibraryList: View {
    let library: BaseItem
    let model: MusicLibraryModel
    let shuffleAll: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.pageWidth) private var width
    @Environment(\.theme) private var theme

    var body: some View {
        let id = library.id
        let recent = model.sections.first { $0.id == "recent" }?.items ?? []
        let saved = app.downloads?.songs.isEmpty == false
        let coverColumns = MusicLayout.coverColumns(width)
        let cardWidth = Layout.cardWidth(width, columns: coverColumns)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(library.name ?? "Music").font(.system(size: Layout.pageTitle, weight: .bold)).foregroundStyle(theme.primaryText)
                    if let lede = model.lede { Text(lede).font(.pageLede).foregroundStyle(theme.secondaryText) }
                }
                VStack(spacing: 0) {
                    MusicListRow(title: "Artists", symbol: "music.microphone") { navigate(.musicGrid(MusicGrid(title: "Artists", kind: .artists, libraryId: id))) }
                    MusicListRow(title: "Albums", symbol: "square.stack") { navigate(.musicGrid(MusicGrid(title: "Albums", kind: .albums, libraryId: id))) }
                    MusicListRow(title: "Songs", symbol: "music.note") { navigate(.musicGrid(MusicGrid(title: "Songs", kind: .songs, libraryId: id))) }
                    MusicListRow(title: "Genres", symbol: "guitars") { navigate(.musicGrid(MusicGrid(title: "Genres", kind: .genres, libraryId: id))) }
                    if saved {
                        MusicListRow(title: "Downloaded", symbol: "arrow.down.circle") { navigate(.musicGrid(MusicGrid(title: "Downloaded", kind: .downloaded, libraryId: id))) }
                    }
                }
                Button(action: shuffleAll) {
                    Label("Shuffle All", systemImage: "shuffle").font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.bordered).tint(theme.accent)
                .accessibilityIdentifier("music.shuffleAll")
                if !recent.isEmpty {
                    Text("Recently Added").font(.sectionTitle).foregroundStyle(theme.primaryText)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Layout.cardSpacing, alignment: .top), count: coverColumns),
                              alignment: .leading, spacing: Layout.cardSpacing * 1.5) {
                        ForEach(recent.prefix(12)) { album in
                            SquareCard(album, subtitle: album.albumArtist, progress: nil, width: cardWidth) { app.openMusic(album, navigate: navigate) }
                                .contextMenu { MusicContextMenu(item: album) }
                        }
                    }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, 20)
        }
        .background(theme.backgroundGradient.ignoresSafeArea())
        .hidesNavigationBar()
    }
}

/// One line of a music list: an optional symbol or picture, the name, and a
/// chevron, over a hairline.
struct MusicListRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    let leading: Leading
    let action: () -> Void
    @Environment(\.theme) private var theme

    init(title: String, subtitle: String? = nil, @ViewBuilder leading: () -> Leading, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading()
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).foregroundStyle(theme.primaryText).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.smallText).foregroundStyle(theme.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondaryText.opacity(0.7))
            }
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
        .accessibilityIdentifier("music.row.\(title)")
    }
}

extension MusicListRow where Leading == EmptyView {
    init(title: String, subtitle: String? = nil, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, leading: { EmptyView() }, action: action)
    }
}

extension MusicListRow where Leading == MusicRowSymbol {
    init(title: String, symbol: String, action: @escaping () -> Void) {
        self.init(title: title, leading: { MusicRowSymbol(name: symbol) }, action: action)
    }
}

struct MusicRowSymbol: View {
    let name: String
    @Environment(\.theme) private var theme
    var body: some View {
        Image(systemName: name).font(.title3).foregroundStyle(theme.accent).frame(width: 30)
    }
}

/// An artist's round picture in a list.
struct ArtistThumb: View {
    let artist: BaseItem
    var body: some View {
        Artwork(item: artist, kind: .poster, width: 48)
            .frame(width: 48, height: 48)
            .clipShape(Circle())
    }
}

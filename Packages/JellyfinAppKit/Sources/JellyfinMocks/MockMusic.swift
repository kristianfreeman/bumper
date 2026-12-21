public import Foundation
public import JellyfinAPI
import Synchronization

/// Music for the mock server, from TestMedia/music
/// (`scripts/make-music-media.sh`): a "Music" library of three albums by
/// two artists. Each album is one continuous tone cut into songs, so a gap
/// between songs can be heard.
///
/// Songs stream from `/Audio/{id}/universal` as their own files, with byte
/// ranges, as Jellyfin direct-plays them.
public enum MockMusic {
    struct Album: Codable {
        struct Song: Codable { var file: String; var title: String; var duration: Double; var disc: Int? }
        var id: String
        var title: String
        var artist: String
        var artistId: String
        var year: Int
        var genre: String
        var songs: [Song]
    }

    public static let viewId = "view-music"
    private static let state = Mutex<(directory: URL?, albums: [Album])>((nil, []))

    public static func configure(directory: URL) {
        guard let data = try? Data(contentsOf: directory.appending(path: "manifest.json")),
              let albums = try? JSONDecoder().decode([Album].self, from: data) else { return }
        state.withLock { $0 = (directory, albums) }
    }

    public static var isConfigured: Bool { state.withLock { !$0.albums.isEmpty } }
    private static var manifest: [Album] { state.withLock { $0.albums } }

    static var view: BaseItem {
        var v = BaseItem(id: viewId, name: "Music", kind: .collectionFolder)
        v.collectionType = "music"
        v.imageTags = ["Primary": "vm"]
        return v
    }

    static func isMusic(_ id: String) -> Bool { id == viewId || id.hasPrefix("album-") || id.hasPrefix("artist-") || id.hasPrefix("song-") }

    // MARK: Items

    static var artists: [BaseItem] {
        var seen: [String: BaseItem] = [:]
        for a in manifest where seen[a.artistId] == nil {
            var artist = BaseItem(id: a.artistId, name: a.artist, kind: .musicArtist)
            artist.imageTags = ["Primary": "p\(a.artistId)"]
            artist.genres = [a.genre]
            seen[a.artistId] = artist
        }
        return seen.values.sorted { ($0.name ?? "") < ($1.name ?? "") }
    }

    static var albums: [BaseItem] { manifest.enumerated().map { album($1, order: $0) } }

    private static func album(_ a: Album, order: Int) -> BaseItem {
        var item = BaseItem(id: a.id, name: a.title, kind: .musicAlbum)
        item.albumArtist = a.artist
        item.albumArtists = [NameIdPair(id: a.artistId, name: a.artist)]
        item.artists = [a.artist]
        item.productionYear = a.year
        item.genres = [a.genre]
        item.parentId = viewId
        item.isFolder = true
        item.childCount = a.songs.count
        item.imageTags = ["Primary": "p\(a.id)"]
        item.runTimeTicks = Int64(a.songs.reduce(0) { $0 + $1.duration } * Double(BaseItem.ticksPerSecond))
        item.dateCreated = Date(timeIntervalSince1970: 1_700_000_000 + Double(order) * 86_400)
        return item
    }

    static var songs: [BaseItem] { manifest.flatMap(songs(of:)) }

    private static func songs(of a: Album) -> [BaseItem] {
        a.songs.enumerated().map { i, s in
            var song = BaseItem(id: songId(a, i), name: s.title, kind: .audio)
            song.album = a.title
            song.albumId = a.id
            song.albumPrimaryImageTag = "p\(a.id)"
            song.albumArtist = a.artist
            song.albumArtists = [NameIdPair(id: a.artistId, name: a.artist)]
            song.artists = [a.artist]
            song.artistItems = [NameIdPair(id: a.artistId, name: a.artist)]
            song.parentId = a.id
            song.indexNumber = s.disc.map { d in a.songs[..<i].filter { $0.disc == d }.count + 1 } ?? i + 1
            song.parentIndexNumber = s.disc ?? 1
            song.productionYear = a.year
            song.runTimeTicks = Int64(s.duration * Double(BaseItem.ticksPerSecond))
            song.container = URL(filePath: s.file).pathExtension
            song.mediaType = "Audio"
            return song
        }
    }

    private static func songId(_ a: Album, _ i: Int) -> String { "song-\(a.id.dropFirst(6))-\(i)" }

    static func item(id: String) -> BaseItem? {
        if id == viewId { return view }
        return albums.first { $0.id == id } ?? artists.first { $0.id == id } ?? songs.first { $0.id == id }
    }

    /// `/Items` for the music library: albums, songs, an album's songs, an artist's.
    static func items(_ q: [String: String]) -> [BaseItem]? {
        let types = Set((q["includeitemtypes"] ?? "").split(separator: ",").map(String.init))
        let parent = q["parentid"]
        let byArtist = q["artistids"] ?? q["albumartistids"]
        guard parent.map(isMusic) ?? (byArtist != nil || types == ["MusicAlbum"] || types == ["Audio"]) else { return nil }
        var out: [BaseItem]
        if let parent, let a = manifest.first(where: { $0.id == parent }) {
            out = songs(of: a)
        } else if types.contains("MusicAlbum") {
            out = albums
        } else {
            out = songs
        }
        if let ids = byArtist.map({ Set($0.split(separator: ",").map(String.init)) }) {
            out = out.filter { !Set(($0.albumArtists ?? []).compactMap(\.id)).isDisjoint(with: ids) }
        }
        if let genres = q["genres"], !genres.isEmpty {
            let wanted = Set(genres.split(separator: "|").map(String.init))
            out = out.filter { !Set($0.genres ?? [a(for: $0)?.genre].compactMap { $0 }).isDisjoint(with: wanted) }
        }
        let filters = q["filters"] ?? ""
        if filters.contains("IsPlayed") { out = out.filter(\.isPlayed) }
        if filters.contains("IsFavorite") { out = out.filter(\.isFavorite) }
        if let term = q["searchterm"]?.lowercased(), !term.isEmpty {
            out = out.filter { ($0.name ?? "").lowercased().contains(term) || ($0.albumArtist ?? "").lowercased().contains(term) }
        }
        if let start = q["namestartswithorgreater"]?.trimmingCharacters(in: .whitespaces).lowercased(), !start.isEmpty {
            out = out.filter { MockJellyfinProtocol.sortKey($0.name ?? "") >= start }
        }
        let sort = q["sortby"] ?? ""
        if sort.hasPrefix("DateCreated") { out.sort { ($0.dateCreated ?? .distantPast) > ($1.dateCreated ?? .distantPast) } }
        else if sort.hasPrefix("Random") { out.reverse() }
        else if sort.hasPrefix("SortName") { out.sort { MockJellyfinProtocol.sortKey($0.name ?? "") < MockJellyfinProtocol.sortKey($1.name ?? "") } }
        return out
    }

    private static func a(for item: BaseItem) -> Album? { manifest.first { $0.id == item.albumId } }

    static var genres: [String] { Array(Set(manifest.map(\.genre))).sorted() }

    // MARK: Audio

    static func audio(itemId: String, range: String?) -> (Int, Data, [String: String])? {
        let (directory, albums) = state.withLock { ($0.directory, $0.albums) }
        guard let directory else { return nil }
        for a in albums {
            for (i, s) in a.songs.enumerated() where songId(a, i) == itemId {
                return MockMedia.serve(directory.appending(path: s.file), range: range)
            }
        }
        return nil
    }
}

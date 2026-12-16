import JellyfinAPI

/// A whole list from the music library: every album, artist, song or genre
/// in it (albums: of a genre), or the albums on this device.
nonisolated struct MusicGrid: Hashable, Codable, Sendable {
    enum Kind: String, Hashable, Codable, Sendable { case albums, artists, songs, genres, downloaded }
    var title: String
    var kind: Kind
    var libraryId: String
    var genre: String?
}

/// What the music pages ask the server for.
extension JellyfinClient {
    /// An album's songs in disc and track order.
    func songs(album id: String) async throws -> [BaseItem] {
        var q = ItemQuery(parentId: id, includeItemTypes: [.audio], sortBy: ["ParentIndexNumber", "IndexNumber", "SortName"], limit: 1000)
        q.imageTypes = [.primary]
        q.enableTotalRecordCount = false
        return try await items(q).items
    }

    /// Everything by an artist: their albums newest first, each in track order.
    func songs(artist id: String) async throws -> [BaseItem] {
        var q = ItemQuery(includeItemTypes: [.audio], sortBy: ["ProductionYear", "Album", "ParentIndexNumber", "IndexNumber", "SortName"], sortOrder: .descending, limit: 2000)
        q.artistIds = [id]
        q.imageTypes = [.primary]
        q.enableTotalRecordCount = false
        let songs = try await items(q).items
        // Newest album first, but each album from its first track.
        let albums = songs.reduce(into: [String]()) { order, s in
            let key = s.albumId ?? s.album ?? ""
            if !order.contains(key) { order.append(key) }
        }
        let byAlbum = Dictionary(grouping: songs) { $0.albumId ?? $0.album ?? "" }
        return albums.flatMap { key in (byAlbum[key] ?? []).sorted(by: MusicOrder.track) }
    }

    /// An artist's albums, newest first.
    func albums(artist id: String) async throws -> [BaseItem] {
        var q = ItemQuery(includeItemTypes: [.musicAlbum], sortBy: ["ProductionYear", "PremiereDate", "SortName"], sortOrder: .descending, limit: 300)
        q.albumArtistIds = [id]
        q.enableTotalRecordCount = false
        return try await items(q).items
    }

    /// The songs of theirs played most (by you), for an artist's page.
    func topSongs(artist id: String, limit: Int = 10) async throws -> [BaseItem] {
        var q = ItemQuery(includeItemTypes: [.audio], sortBy: ["PlayCount", "SortName"], sortOrder: .descending, limit: limit)
        q.artistIds = [id]
        q.imageTypes = [.primary]
        q.enableTotalRecordCount = false
        return try await items(q).items
    }

    /// The songs behind a card: an album's, an artist's, or the song itself.
    func songs(for item: BaseItem) async throws -> [BaseItem] {
        switch item.kind {
        case .musicAlbum: try await songs(album: item.id)
        case .musicArtist: try await songs(artist: item.id)
        case .audio: [item]
        default: []
        }
    }
}

enum MusicOrder {
    /// Disc, then track, then name.
    static func track(_ a: BaseItem, _ b: BaseItem) -> Bool {
        (a.parentIndexNumber ?? 1, a.indexNumber ?? 0, a.name ?? "") < (b.parentIndexNumber ?? 1, b.indexNumber ?? 0, b.name ?? "")
    }
}

extension BaseItem {
    /// Seconds, from the run time.
    var seconds: Double { runTimeTicks.map { Double($0) / Double(BaseItem.ticksPerSecond) } ?? 0 }
}

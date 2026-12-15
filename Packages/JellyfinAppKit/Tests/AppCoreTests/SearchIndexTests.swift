@testable import AppCore
import Foundation
import JellyfinAPI
import JellyfinMocks
import Synchronization
import Testing

@Suite("Search index & matcher")
struct SearchIndexTests {
    private func movie(_ id: String, _ name: String, year: Int? = nil, original: String? = nil, genres: [String]? = nil,
                       rating: Double? = nil, minutes: Int? = nil, played: Bool = false, favorite: Bool = false) -> BaseItem {
        var m = BaseItem(id: id, name: name, kind: .movie)
        m.productionYear = year
        m.originalTitle = original
        m.genres = genres
        m.communityRating = rating
        m.runTimeTicks = minutes.map { Int64($0) * 60 * BaseItem.ticksPerSecond }
        m.userData = UserItemData(isFavorite: favorite, played: played)
        return m
    }

    private func show(_ id: String, _ name: String, year: Int? = nil, genres: [String]? = nil) -> BaseItem {
        var s = BaseItem(id: id, name: name, kind: .series)
        s.productionYear = year
        s.genres = genres
        return s
    }

    @Test func punctuationArticlesDiacriticsAndCompactFormsMatchReliably() {
        let catalog = SearchCatalog(items: [
            movie("1", "Spider-Man"),
            movie("2", "Spider-Man: Into the Spider-Verse"),
            movie("3", "WALL·E"),
            movie("4", "Amélie"),
            show("5", "The Simpsons"),
            show("6", "It's Always Sunny in Philadelphia"),
            show("7", "M*A*S*H"),
            movie("8", "21"),
            movie("9", "21 Jump Street"),
            movie("10", "21 Grams"),
            movie("11", "M"),
            movie("12", "Mad Max"),
        ])

        #expect(catalog.search("spiderman").first?.id == "1")
        #expect(catalog.search("spider verse").first?.id == "2")
        #expect(catalog.search("walle").first?.id == "3")
        #expect(catalog.search("amelie").first?.id == "4")
        #expect(catalog.search("simpsons").first?.id == "5")
        #expect(catalog.search("simp").first?.id == "5")
        #expect(catalog.search("its always sunny").first?.id == "6")
        #expect(catalog.search("mash").first?.id == "7")
        #expect(catalog.search("21").map(\.id) == ["8", "10", "9"])
        // Single-character title and prefix work without requiring 2+ chars.
        let single = catalog.search("m")
        #expect(single.first?.id == "11")
        #expect(single.contains { $0.id == "12" })
        #expect(!single.contains { $0.id == "3" })
    }

    @Test func multiWordAcronymsTyposYearAndSecondaryFieldsMatch() {
        var album = BaseItem(id: "alb-1", name: "The Dark Side of the Moon", kind: .musicAlbum)
        album.albumArtist = "Pink Floyd"
        let catalog = SearchCatalog(items: [
            movie("lotr", "The Lord of the Rings: The Fellowship of the Ring", year: 2001),
            show("got", "Game of Thrones", year: 2011),
            show("iasip", "It's Always Sunny in Philadelphia", year: 2005),
            movie("shaw", "The Shawshank Redemption", year: 1994),
            movie("inter", "Interstellar", year: 2014),
            show("sev", "Severance", year: 2022),
            movie("dk", "The Dark Knight", year: 2008),
            movie("bat89", "Batman", year: 1989),
            movie("bat22", "The Batman", year: 2022),
            movie("spirit", "Spirited Away", year: 2001, original: "Sen to Chihiro no Kamikakushi"),
            album,
        ])

        // Word-prefix in order and out of order
        #expect(catalog.search("lord rings").first?.id == "lotr")
        #expect(catalog.search("dark kni").first?.id == "dk")
        #expect(catalog.search("knight dark").first?.id == "dk")

        // Acronyms
        #expect(catalog.search("lotr").first?.id == "lotr")
        #expect(catalog.search("got").first?.id == "got")
        #expect(catalog.search("iasip").first?.id == "iasip")

        // Typos (deletions, substitutions, transpositions)
        #expect(catalog.search("shawsank").first?.id == "shaw")
        #expect(catalog.search("interstelar").first?.id == "inter")
        #expect(catalog.search("sevrance").first?.id == "sev")
        #expect(catalog.search("drak knight").first?.id == "dk")

        // Year-assisted disambiguation
        #expect(catalog.search("batman 1989").first?.id == "bat89")
        #expect(catalog.search("batman 2022").first?.id == "bat22")

        // Original title & album artist
        #expect(catalog.search("chihiro").first?.id == "spirit")
        #expect(catalog.search("pink floyd").first?.id == "alb-1")

        // No junk false positives
        #expect(catalog.search("xyzzy").isEmpty)
        #expect(catalog.search("funny 80s comedy").isEmpty)
    }

    @Test func localCollectionFilterEvaluatesAllFacetsAndGenreAliases() {
        let catalog = SearchCatalog(items: [
            movie("m1", "Space Laughs", year: 1985, genres: ["Sci-Fi", "Comedy"], rating: 8.2, minutes: 85, played: false, favorite: true),
            movie("m2", "Long Space Epic", year: 1984, genres: ["Science Fiction"], rating: 8.5, minutes: 165, played: false),
            movie("m3", "Seen Space Comedy", year: 1988, genres: ["Sci-Fi", "Comedy"], rating: 8.0, minutes: 80, played: true),
            show("s1", "Galactic Show", year: 1987, genres: ["Sci-Fi & Fantasy"]),
        ])

        var filter = CollectionFilter(base: ItemQuery(includeItemTypes: [.movie, .series]), libraryName: "Everything")
        filter.genre = "Science Fiction"
        filter.decade = 1980
        filter.watched = .unwatched
        filter.maxMinutes = 90
        let matched = catalog.filter(filter)
        // Matches both "Sci-Fi" movie and "Sci-Fi & Fantasy" show (no runtime on series), excludes long & watched movies.
        #expect(Set(matched.map(\.id)) == ["m1", "s1"])

        // Respects optimistic playedNow overrides immediately.
        let afterWatched = catalog.filter(filter, playedNow: ["m1": true])
        #expect(afterWatched.map(\.id) == ["s1"])

        // Favourites filter.
        var fav = CollectionFilter(base: ItemQuery(includeItemTypes: [.movie]), libraryName: "Movies")
        fav.favourites = true
        #expect(catalog.filter(fav).map(\.id) == ["m1"])
    }

    @Test func indexRefreshesFromClientCachesOnDiskAndIncludesDownloads() async {
        MockJellyfinProtocol.latency.withLock { $0 = .zero }
        let client = JellyfinClient(
            baseURL: MockJellyfinProtocol.baseURL,
            clientInfo: ClientInfo(client: "T", device: "D", deviceId: "x", version: "1"),
            accessToken: MockJellyfinProtocol.token,
            userId: MockJellyfinProtocol.userId,
            session: JellyfinClient.makeSession(protocolClasses: [MockJellyfinProtocol.self])
        )
        let cache = ContentCache(name: "search-index-test-\(UUID().uuidString)")
        let index = SearchIndex(cache: cache)
        let offline = movie("offline-1", "Airplane Mode Classic", year: 1980)

        await index.refresh(client: client, accountId: "acct-1", downloads: [offline], force: true)
        #expect(index.snapshot.count > 600)
        #expect(!index.snapshot.genres.isEmpty)
        #expect(index.snapshot.search("airplane mode").first?.id == "offline-1")
        // Partial prefix of a real mock title works synchronously with 0 ms delay.
        let sample = MockCatalog.shared.movies[0]
        let name = sample.name ?? ""
        let prefix = String(name.prefix(max(6, name.count - 3)))
        #expect(index.snapshot.search(prefix).contains { $0.id == sample.id })

        // New SearchIndex instance hydrates immediately from ContentCache on disk.
        let cold = SearchIndex(cache: cache)
        await cold.attach(accountId: "acct-1")
        #expect(cold.snapshot.count >= 600)
        await cache.removeAll()
    }

    @Test func fiveThousandItemsSearchStaysFast() {
        var items: [BaseItem] = []
        items.reserveCapacity(5_000)
        for i in 0..<4_999 {
            items.append(movie("m-\(i)", "Library Movie Title Number \(i)", year: 1970 + (i % 55), genres: ["Drama"]))
        }
        items.append(movie("target", "The Shawshank Redemption", year: 1994, genres: ["Drama"]))
        let catalog = SearchCatalog(items: items)

        let start = ContinuousClock.now
        let prefixHits = catalog.search("shaw")
        let typoHits = catalog.search("shawsank")
        let elapsed = ContinuousClock.now - start

        #expect(prefixHits.first?.id == "target")
        #expect(typoHits.first?.id == "target")
        #expect(elapsed < .milliseconds(500), "5k catalog search took \(elapsed)")
    }
}

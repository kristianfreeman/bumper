import AppCore
import DesignSystem
import Foundation
import JellyfinAPI
import JellyfinMocks
import Synchronization
import Testing
@testable import AppFeatures

/// A library's Discover lines past its first few: titles at once, posters
/// and a line of copy as each comes near, and one with nothing in it gone.
@MainActor
@Suite("Shelves", .serialized)
struct ShelvesTests {
    static func client() -> JellyfinClient {
        MockJellyfinProtocol.latency.withLock { $0 = .zero }
        return JellyfinClient(baseURL: MockJellyfinProtocol.baseURL, clientInfo: ClientInfo(client: "T", device: "D", deviceId: "x", version: "1"),
                              accessToken: MockJellyfinProtocol.token, userId: MockJellyfinProtocol.userId,
                              session: JellyfinClient.makeSession(protocolClasses: [MockJellyfinProtocol.self]))
    }

    @Test func aLibrarysRowsFillAsTheyComeNearAndEmptyOnesGo() async throws {
        let client = Self.client()
        let movies = try #require(try await client.userViews().items.first { $0.collectionType == "movies" })
        let rows = await Shelves.library(movies, collections: nil, client: client)
        #expect(rows.contains { $0.id.hasPrefix("genre-") }, "no genre rows")
        #expect(rows.contains { $0.id.hasSuffix("decade-1950") }, "no decades")
        #expect(rows.allSatisfy { $0.items.isEmpty }, "rows loaded before they came near")

        let shelves = LazyShelves()
        shelves.replace(rows)
        let genre = try #require(rows.first { $0.id.hasPrefix("genre-") })
        // Posters, and a line held blank (nothing moves when it comes)…
        #expect(genre.style == .poster && genre.subtitle == " ")
        await shelves.near(genre.id, client: client)
        let filled = try #require(shelves.sections.first { $0.id == genre.id })
        #expect(!filled.items.isEmpty)
        // …then written from what's in it.
        #expect(filled.subtitle?.first?.isNumber == true, "line: \(filled.subtitle ?? "nil")")
        // A row nothing's in: asked for, empty, gone.
        var nothing = ItemQuery(includeItemTypes: [.movie], limit: 24)
        nothing.genres = ["No Such Genre"]
        shelves.replace(shelves.sections + [Shelves.shelf("empty", "Nothing", subtitle: nil, nothing)])
        await shelves.near("empty", client: client)
        #expect(!shelves.sections.contains { $0.id == "empty" })
    }

    @Test func localSearchCatalogFillsGenresAndDiscoverPreviewsInstantly() async throws {
        let client = Self.client()
        let catalog = SearchCatalog(items: MockCatalog.shared.movies + MockCatalog.shared.series)
        let movies = try #require(MockCatalog.shared.views.first { $0.collectionType == "movies" })
        let rows = await Shelves.library(movies, collections: nil, client: client, catalog: catalog)
        let genre = try #require(rows.first { $0.id.hasPrefix("genre-") })
        #expect((genre.total ?? 0) > 0)

        let shelves = LazyShelves()
        shelves.replace(rows)
        await shelves.near(genre.id, client: client, catalog: catalog)
        let filled = try #require(shelves.sections.first { $0.id == genre.id })
        #expect(!filled.items.isEmpty)
        #expect(filled.items.count <= Shelves.rowLimit)
        #expect(filled.subtitle?.first?.isNumber == true, "line: \(filled.subtitle ?? "nil")")
    }

    @Test func detailPrefetcherMatchesBackdropKeyAndUsesWebp() throws {
        let client = Self.client()
        let movie = try #require(MockCatalog.shared.movies.first { ArtworkSource.resolve($0, .backdrop) != nil })
        let prefetched = DetailPrefetcher.imageRequests(for: movie, client: client, displayScale: 2)
        let expectedBackdrop = try #require(ArtworkSource.resolve(movie, .backdrop)?.request(client: client, pixelWidth: 1920))
        #expect(prefetched.contains { $0.key == expectedBackdrop.key })
        let query = URLComponents(url: expectedBackdrop.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "format" }?.value == "Webp")
        #expect(query.first { $0.name == "quality" }?.value == "82")
    }
}

#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
import AppCore
import JellyfinAPI
import JellyfinMocks
import SwiftUI
import Testing

extension OnScreen {
    @Suite("Search")
    struct Search {
        @Test func fuzzyTitlePrefixAndPeopleAppearOnSearchPage() async throws {
            let movie = MockCatalog.shared.movies[0]
            let title = try #require(movie.name)
            // Misspell a character in the first word (or omit spaces) to verify local fuzzy matching works on-screen.
            let words = title.split(separator: " ").map(String.init)
            let query = words.joined()                  // e.g. "TheSilentHarbor" — exact substring fails on server, local index finds it
            let page = Screen(["-searchQuery", query]) { _ in RoutedStack { SearchView() } }
            try await page.wait(for: "search.section.movies")
            #expect(page.text(title) != nil)
            page.snapshot("search-fuzzy-title")
        }

        @Test func searchingAPersonShowsPeopleSection() async throws {
            let film = MockCatalog.shared.movies[0]
            let client = JellyfinClient(
                baseURL: MockJellyfinProtocol.baseURL,
                clientInfo: ClientInfo(client: "T", device: "D", deviceId: "x", version: "1"),
                accessToken: MockJellyfinProtocol.token,
                userId: MockJellyfinProtocol.userId,
                session: JellyfinClient.makeSession(protocolClasses: [MockJellyfinProtocol.self])
            )
            let detailed = try await client.item(id: film.id)
            let personName = try #require(detailed.people?.first?.name)
            let page = Screen(["-searchQuery", personName]) { _ in RoutedStack { SearchView() } }
            try await page.wait(for: "search.section.people")
            #expect(page.text(personName) != nil)
            page.snapshot("search-people")
        }

        @Test func describingAMoodUnderstandsAndShowsFilteredLibrary() async throws {
            let page = Screen(["-searchQuery", "funny films from the 80s", "-searchEndpoint", "http://localhost:9/v1/interpret"]) { _ in
                RoutedStack { SearchView() }
            }
            let understood = try await page.wait(for: "search.understood")
            #expect(understood.value == "device")
            try await page.wait(for: "search.viewAll")
            page.snapshot("search-understood")
        }

        @Test func phoneSearchLayoutRendersResultsCleanly() async throws {
            let page = Screen(["-searchQuery", "crimsn", "-searchEndpoint", "http://localhost:9/v1/interpret"], size: Screen.phone) { _ in
                RoutedStack { SearchView() }
            }
            try await page.wait(for: "search.section.movies")
            page.snapshot("search-phone-fuzzy")
        }
    }
}
#endif

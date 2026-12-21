#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
@testable import DesignSystem
import AppCore
import JellyfinAPI
import JellyfinMocks
import SwiftUI
import Testing

extension OnScreen {
    /// Home and the libraries: a few rows of what you act on now, then
    /// Discover — a line each, opening its set as a grid.
    @Suite("Browse")
    struct Browse {
        @Test func homeIsRowsThenDiscoverLinesThatOpenGrids() async throws {
            let page = Screen([], size: Screen.page) { _ in RoutedStack { HomeView() } }
            try await page.wait(for: "collection.resume")
            try await page.wait(for: "home.discover")
            page.snapshot("browse-home")
            // What's new opens its own page; a set (the best rated) its grid.
            try await page.wait(for: "discover.home-top")
            page.snapshot("browse-home-discover")
            try await page.press("discover.home-top")
            try await page.wait(forAny: "grid.")
            page.snapshot("browse-discover-grid")
        }

        @Test func aLibraryIsAllThenDiscover() async throws {
            let page = Screen(route: "library:\(MockCatalog.moviesViewId)")
            try await page.wait(for: "library.all")
            try await page.wait(forAny: "discover.")
            page.snapshot("browse-library")
            try await page.press("library.all")
            try await page.wait(forAny: "grid.")
            page.snapshot("browse-library-all")
        }

        @Test func aPhoneHasTheSameListOneColumn() async throws {
            let page = Screen([], size: CGSize(width: 402, height: 874)) { _ in RoutedStack { HomeView() } }
            try await page.wait(for: "home.discover")
            page.snapshot("browse-home-phone")
        }

        @Test func homeContinueWatchingUpdatesImmediatelyOnRemoveWatchedAndStartOver() async throws {
            let page = Screen([], size: Screen.page) { _ in RoutedStack { HomeView() } }
            let initial = try await page.wait(forAny: "card.resume.")
            let firstEl = try #require(initial.first)
            let firstId = String(firstEl.id.dropFirst("card.resume.".count))
            let first = BaseItem(id: firstId, name: nil, kind: .movie)

            page.app.removeFromContinueWatching(first)
            try await page.waitUntilGone("card.resume.\(firstId)")

            if let secondEl = page.elements(prefix: "card.resume.").first {
                let secondId = String(secondEl.id.dropFirst("card.resume.".count))
                let second = BaseItem(id: secondId, name: nil, kind: .movie)
                page.app.setPlayed(second, true)
                try await page.waitUntilGone("card.resume.\(secondId)")
            }

            if let thirdEl = page.elements(prefix: "card.resume.").first {
                let thirdId = String(thirdEl.id.dropFirst("card.resume.".count))
                let third = BaseItem(id: thirdId, name: nil, kind: .movie)
                page.app.startOverNextTime(third)
                try await page.waitUntilGone("card.resume.\(thirdId)")
                #expect(!page.app.hasResume(third))
            }
        }

        @Test func libraryContinueWatchingHonoursRemoveFromContinueWatching() async throws {
            let page = Screen(route: "library:\(MockCatalog.moviesViewId)")
            let cards = try await page.wait(forAny: "card.resume.")
            let card = try #require(cards.first)
            let id = String(card.id.dropFirst("card.resume.".count))
            page.app.removeFromContinueWatching(BaseItem(id: id, name: nil, kind: .movie))
            try await page.waitUntilGone("card.resume.\(id)")
        }

        @Test func filteredCollectionsRemoveItemsWhenWatchedOrUnfavourited() async throws {
            var q = ItemQuery(parentId: MockCatalog.moviesViewId, includeItemTypes: [.movie], sortBy: ["SortName"], limit: 100)
            q.filters = ["IsUnplayed"]
            let unwatchedSpec = GridSpec(title: "Unwatched", filter: CollectionFilter(base: q, libraryName: "Movies"))
            let unwatched = Screen([], size: Screen.page) { _ in RoutedStack { CollectionPage(spec: unwatchedSpec) } }
            let cards = try await unwatched.wait(forAny: "grid.")
            let card = try #require(cards.first)
            let id = String(card.id.dropFirst("grid.".count))
            unwatched.app.setPlayed(BaseItem(id: id, name: nil, kind: .movie), true)
            try await unwatched.waitUntilGone("grid.\(id)")

            var favQ = ItemQuery(parentId: MockCatalog.moviesViewId, includeItemTypes: [.movie], sortBy: ["SortName"], limit: 100)
            favQ.filters = ["IsFavorite"]
            let favSpec = GridSpec(title: "Favourites", filter: CollectionFilter(base: favQ, libraryName: "Movies"))
            let favs = Screen([], size: Screen.page) { _ in RoutedStack { CollectionPage(spec: favSpec) } }
            let favCards = try await favs.wait(forAny: "grid.")
            let favCard = try #require(favCards.first)
            let favId = String(favCard.id.dropFirst("grid.".count))
            favs.app.setFavorite(BaseItem(id: favId, name: nil, kind: .movie), false)
            try await favs.waitUntilGone("grid.\(favId)")
        }

        @Test func letterIndexJumpsStraightToLetterOnAllMoviesAndBackToTop() async throws {
            let page = Screen(route: "library:\(MockCatalog.moviesViewId)")
            try await page.wait(for: "library.all")
            try await page.press("library.all")
            let initial = try await page.wait(forAny: "grid.")
            let firstBefore = try #require(initial.first)
            try await page.wait(for: "letter.S")

            try await page.press("letter.S")
            try await page.waitUntil("grid jumped to S or later") {
                guard let shown = page.elements(prefix: "grid.").first else { return false }
                guard shown.id != firstBefore.id else { return false }
                return !LetterIndex.precedes(LetterIndex.letter(shown.label), "S")
            }

            try await page.press("letter.#")
            try await page.wait(for: firstBefore.id)
        }

        @Test func letterIndexResolvesExactNextOrPreviousAvailableLetter() {
            let firsts = ["A": "id-a", "M": "id-m", "W": "id-w"]
            #expect(LetterIndex.resolve("M", in: firsts) == "id-m")
            #expect(LetterIndex.resolve("Q", in: firsts) == "id-w")
            #expect(LetterIndex.resolve("Z", in: firsts) == "id-w")
            #expect(LetterIndex.resolve("#", in: firsts) == "id-a")
        }
    }
}
#endif

#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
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
    }
}
#endif

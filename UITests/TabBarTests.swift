import XCTest

/// The sidebar along the TV's left edge (`tabViewStyle(.sidebarAdaptable)`):
/// reached from the page with Left, Up (from the top row), and Menu, and left
/// with Right back to the page's cards.
@MainActor
final class TabBarTests: XCTestCase {
    /// Up from the first card, and Menu, both put focus on the sidebar; Right
    /// goes back to the cards.
    func testUpAndMenuReachTheTabsAndDownComesBack() {
        let app = launchHome()
        let remote = XCUIRemote.shared
        remote.press(.up)
        onTabs(app)
        let afterUp = focusedDescription(app)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/tabbar.png"))
        }
        XCTAssertTrue(afterUp.hasPrefix("TABBAR"), "Up from the first card: focus on \(afterUp), not the sidebar")
        remote.press(.right)
        // Back on the page: a Home card or Discover row.
        let onPage = { ["card.", "discover."].contains { app.focused.identifier.hasPrefix($0) } }
        waitUntil(2) { onPage() }
        XCTAssertTrue(onPage(), "Right from the sidebar: focus on \(focusedDescription(app)), not the page")
        remote.press(.menu)
        XCTAssertTrue(onTabs(app), "Menu: focus on \(focusedDescription(app)), not the sidebar")
    }

    /// Scrolled down the page, Menu goes back to the sidebar (in one press
    /// or two, as in Apple's apps).
    func testMenuFromALowerRowReachesTheTabs() {
        let app = launchHome()
        let remote = XCUIRemote.shared
        for _ in 0..<3 { remote.press(.down, movingFocusIn: app) }
        let onCard = focusedDescription(app)
        remote.press(.menu)
        if !onTabs(app) { remote.press(.menu) }
        XCTAssertTrue(onTabs(app), "Menu from \(onCard): focus on \(focusedDescription(app))")
    }

    /// After watching something and leaving the player, the sidebar still answers.
    func testTabsAfterLeavingThePlayer() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-mockHTTP", "-mockPort", "0", "-mockMedia", PlayerTests.media, "-reset", "-autoplay", "media-1"]
        app.launch()
        let time = app.staticTexts["player.time"]
        XCTAssertTrue(time.exists(within: 8), "player didn't open")
        let remote = XCUIRemote.shared
        for _ in 0..<3 where time.exists {                          // hide controls, then leave
            remote.press(.menu)
            time.gone(within: 1)
        }
        XCTAssertFalse(time.exists, "couldn't leave the player")
        XCTAssertTrue(app.descendants(matching: .any)["card.resume.movie-0001"].exists(within: 5))
        app.focusSettles()
        remote.press(.up)
        XCTAssertTrue(onTabs(app), "After the player, Up: focus on \(focusedDescription(app))")
    }
}

/// Along the sidebar: each place's page, your header at the top, and room
/// for every library.
@MainActor
final class TabBarPlacesTests: XCTestCase {
    /// Moving down the sidebar changes the page; Right lands in that page.
    func testMovingAlongTheTabsChangesThePage() {
        let app = launchHome()
        let remote = XCUIRemote.shared
        remote.press(.left)
        XCTAssertTrue(onTabs(app), "Left didn't open sidebar: focus on \(focusedDescription(app))")
        waitUntil(5) { app.cells.count >= 4 }                    // wait for library tabs to populate
        remote.press(.down, movingFocusIn: app)                 // Home → the first library (Movies)
        let tab = focusedDescription(app)
        XCTAssertTrue(tab.hasPrefix("TABBAR"), "Down along the sidebar: focus on \(tab)")
        remote.press(.select)                                   // activate the focused sidebar tab
        // Home has Next Up (`collection.nextup`), while Movies shows its own "Movies" masthead.
        let homeOnly = app.descendants(matching: .any)["collection.nextup"]
        let onHome = { homeOnly.exists && homeOnly.isHittable }
        waitUntil(3) { !onHome() }                              // its page in
        app.focusSettles(quiet: 0.2)
        if focusedDescription(app).hasPrefix("TABBAR") {
            remote.press(.right)
        }
        waitUntil(3) { !onHome() && !focusedDescription(app).hasPrefix("TABBAR") }
        XCTAssertFalse(onHome(), "still on Home after moving to \(tab)")
        XCTAssertFalse(focusedDescription(app).hasPrefix("TABBAR"), "Right from \(tab) didn't reach the page")
    }

    /// Your picture and name sit in the sidebar header, and Settings is at the
    /// end of the sidebar (where Profile lives on tvOS).
    func testTheProfileIsTheLastTab() {
        let app = launchHome()
        let remote = XCUIRemote.shared
        remote.press(.left)
        XCTAssertTrue(onTabs(app), "Left didn't open sidebar")
        XCTAssertTrue(app.staticTexts["Tester"].exists(within: 3), "sidebar header didn't show the user's name")
        let reachedSettings = remote.press(.down, in: app, atMost: 8) { app.focused.buttons["gearshape"].exists }
        XCTAssertTrue(reachedSettings, "couldn't reach Settings in the sidebar (focus: \(focusedDescription(app)))")
        remote.press(.up, movingFocusIn: app)
        XCTAssertTrue(focusedDescription(app).hasPrefix("TABBAR"), "Up from Settings: focus on \(focusedDescription(app))")
    }

    /// A real server's spread of libraries (two books libraries, collections,
    /// playlists, home videos) and two more: every sidebar item fits on screen
    /// and stays within tvOS's 7-tab sidebar ceiling.
    func testEveryLibraryTabFits() {
        let app = launchHome(["-mockLibraries", "Books:books,Collections:boxsets,Playlists:playlists,Videos:homevideos,Kids:movies,Anime:tvshows"])
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(onTabs(app), "Left didn't open sidebar")
        waitUntil(5) { app.cells.count >= 5 }                    // wait for libraries + audiobook check
        app.focusSettles()                                          // the sidebar done growing in
        let window = app.windows.firstMatch.frame
        let tabs = app.cells.allElementsBoundByIndex
            .filter { $0.frame.maxX <= 460 && $0.frame.width > 0 && $0.frame.height > 0 }
        print("TABBAR-DEBUG tabs: \(tabs.count)")
        XCTAssertGreaterThanOrEqual(tabs.count, 5, "too few items in the sidebar")
        XCTAssertLessThanOrEqual(tabs.count, 7, "sidebar exceeded tvOS's 7-tab limit")
        for t in tabs { XCTAssertTrue(window.contains(t.frame), "sidebar item runs off the screen: \(t.frame)") }
    }
}

@MainActor
extension XCTestCase {
    /// What has focus, in one look (each property of an element is another).
    fileprivate func focusedDescription(_ app: XCUIApplication) -> String {
        guard let f = try? app.focused.snapshot() else { return "nothing" }
        // Sidebar cells sit along the left edge of the screen.
        let inTabBar = f.elementType == .cell && f.frame.maxX <= 460
        return "\(inTabBar ? "TABBAR " : "")\(f.elementType.rawValue) '\(f.label)' [\(f.identifier)] \(Int(f.frame.minX)),\(Int(f.frame.minY)) \(Int(f.frame.width))x\(Int(f.frame.height))"
    }

    /// Until focus is in the sidebar, and done moving there (a press while
    /// the bar is still taking it went nowhere).
    @discardableResult
    fileprivate func onTabs(_ app: XCUIApplication, within timeout: TimeInterval = 2) -> Bool {
        guard waitUntil(timeout, { focusedDescription(app).hasPrefix("TABBAR") }) else { return false }
        app.focusSettles(quiet: 0.2)
        return focusedDescription(app).hasPrefix("TABBAR")
    }

    fileprivate func launchHome(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset"] + extra
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["card.resume.movie-0001"].exists(within: 8))
        app.focusSettles()
        return app
    }
}

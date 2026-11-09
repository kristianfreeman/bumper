import XCTest

/// Everything that says it opens a page opens one, and Back returns — tapped
/// through as a person would, on the build you run (`CONFIG=Release
/// scripts/test.sh phone PhoneTapThroughTests`).
///
/// Settings → Component Kit did nothing on a phone: its page existed only in
/// Debug builds, and nothing had tapped it on an iPhone. A row that does
/// nothing when tapped fails here.
@MainActor
final class PhoneTapThroughTests: XCTestCase {
    private func launch(_ route: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", route]
        app.launch()
        return app
    }

    /// Taps it; the page it names must open (not just any page: an unknown
    /// Settings page fell through to Settings again, which looked like
    /// something opened), and Back must bring it back.
    private func opensAPage(_ app: XCUIApplication, _ element: XCUIElement, _ name: String, landsOn: XCUIElement) {
        var tries = 0
        while !(element.exists && element.isHittable), tries < 15 { app.swipeUp(); tries += 1 }
        guard element.isHittable else { return XCTFail("\(name): couldn't scroll to it") }
        element.tap()
        XCTAssertTrue(landsOn.exists(within: 3), "\(name): tapped, and its page didn't open")
        XCTAssertEqual(app.state, .runningForeground, "\(name) crashed the app")
        let back = app.navigationBars.buttons["BackButton"]
        guard back.exists(within: 3) else { return XCTFail("\(name): no way back") }
        back.tap()
        XCTAssertTrue(element.exists(within: 3), "\(name): Back didn't return")
    }

    /// Settings' pages: Themes, Device Capabilities, Component Kit.
    func testSettingsPagesOpen() {
        let app = launch("settings:root")
        XCTAssertTrue(app.staticTexts["Settings"].exists(within: 10), "Settings didn't open")
        // (each is scrolled to: the form builds its rows as they show)
        opensAPage(app, app.descendants(matching: .any)["setting.capabilities"], "Device Capabilities",
                   landsOn: app.staticTexts["Hardware Video Decode"])
        opensAPage(app, app.descendants(matching: .any)["setting.kit"], "Component Kit", landsOn: app.buttons["kit.pill"])
    }

    /// Every component in the kit opens its page.
    func testEveryKitComponentOpens() {
        let app = launch("settings:kit")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'kit.'"))
        XCTAssertTrue(rows.firstMatch.exists(within: 10), "the catalog has no components")
        var done = Set<String>()
        var quietSwipes = 0
        while quietSwipes < 2 {
            let visible = rows.allElementsBoundByIndex.map(\.identifier).filter { !done.contains($0) }
            if visible.isEmpty { app.swipeUp(); quietSwipes += 1; continue }
            quietSwipes = 0
            for id in visible {
                done.insert(id)
                opensAPage(app, app.buttons[id], id, landsOn: app.staticTexts["Presets"])
            }
        }
        XCTAssertGreaterThanOrEqual(done.count, 15, "only reached \(done.sorted())")
    }
}

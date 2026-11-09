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
        // On screen, and clear of the floating tab bar along the bottom (a tap
        // there lands on the bar, not the row).
        let clear = app.windows.firstMatch.frame.maxY - 160
        var tries = 0
        while !(element.exists && element.isHittable && element.frame.maxY < clear), tries < 25 {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            tries += 1
        }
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

    /// Components open their pages (one from each group: every component
    /// opens through the same route, and the fast tier draws every story).
    func testKitComponentsOpen() {
        let app = launch("settings:kit")
        XCTAssertTrue(app.buttons["kit.pill"].exists(within: 10), "the catalog has no components")
        for id in ["kit.foundations.type", "kit.pill", "kit.row", "kit.card.poster", "kit.shelf"] {
            opensAPage(app, app.buttons[id], id, landsOn: app.staticTexts["Presets"])
        }
    }
}

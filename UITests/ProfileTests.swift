import XCTest

/// Profile page on tvOS (reached from Settings → Profile). Its own class (and
/// `scripts/test.sh profile` tier) so every UI run stays inside the 30 s cap.
@MainActor
final class ProfileTests: XCTestCase {
    /// Open Settings → About → Profile and verify your numbers show (and the
    /// sleep timer isn't here — it belongs in the player).
    func testTheProfileTabShowsYourNumbers() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", "settings:about"]
        app.launch()
        let profile = app.buttons["setting.profile"]
        XCTAssertTrue(profile.exists(within: 5), "Profile link not shown in Settings → About")
        let remote = XCUIRemote.shared
        app.focusSettles()
        let focused = app.focused
        for _ in 0..<20 where !profile.hasFocus {
            let f = focused.frame, p = profile.frame
            let dir: XCUIRemote.Button =
                f.maxY < p.minY ? .down :
                f.minY > p.maxY ? .up :
                f.minX > p.maxX ? .left : .right
            remote.press(dir, movingFocusIn: app)
        }
        XCTAssertTrue(profile.hasFocus, "couldn't focus Profile in Settings → About (focus: \(focused.identifier))")
        remote.press(.select)
        XCTAssertFalse(app.buttons["profile.sleep"].exists, "the sleep timer belongs in the player")
        // Not the first tile's label: focus lands on that tile as the page
        // opens, and while it's focused it drops out of the accessibility tree.
        XCTAssertTrue(app.staticTexts["Episodes watched"].exists(within: 5), "Profile didn't open")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "profile-tab"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

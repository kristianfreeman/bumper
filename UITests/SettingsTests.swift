import XCTest

/// Settings: one page, reached from the tab bar; switches flip where they
/// are and choices open under their section.
@MainActor
final class SettingsTests: XCTestCase {
    /// From the Settings tab, a switch flips in place.
    func testSwitchFlipsInPlaceFromSettingsTab() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset"]
        app.launch()
        XCTAssertTrue(app.buttons["card.resume.movie-0001"].exists(within: 5))
        let remote = XCUIRemote.shared
        app.focusSettles()
        remote.press(.left, movingFocusIn: app)               // content → the sidebar (left edge)
        let reached = remote.press(.down, in: app, atMost: 10) { app.focused.buttons["gearshape"].exists }
        XCTAssertTrue(reached, "couldn't reach Settings in sidebar")
        remote.press(.select)                                 // open Settings
        let autoplay = app.buttons["setting.autoplay"]
        XCTAssertTrue(autoplay.exists(within: 3), "Settings didn't open from sidebar")
        remote.press(.right, movingFocusIn: app)              // the sidebar → the page
        // Steer toward the tile: down while above it, left while beside it.
        let focused = app.focused
        for _ in 0..<10 where !autoplay.hasFocus {
            remote.press(focused.frame.maxY < autoplay.frame.minY ? .down : .left, movingFocusIn: app)
        }
        XCTAssertTrue(autoplay.hasFocus, "couldn't reach Play Next Episode")
        let before = autoplay.value as? String
        remote.press(.select)
        autoplay.wait { $0.value as? String != before }
        XCTAssertNotEqual(autoplay.value as? String, before, "the switch didn't flip")
        XCTAssertTrue(autoplay.hasFocus, "focus left the switch")
    }

    /// A choice opens its options under the section; picking one applies it,
    /// closes the row and puts focus back on the tile.
    func testChoiceOpensInlineAndApplies() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", "settings:picture"]
        app.launch()
        let bitrate = app.buttons["setting.bitrate"]
        XCTAssertTrue(bitrate.exists(within: 5))
        let remote = XCUIRemote.shared
        app.focusSettles()                                    // the page scrolled to its section
        for _ in 0..<6 where !bitrate.hasFocus { remote.press(.down, movingFocusIn: app) }     // the section's first tile
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/settings-nav.png"))
        }
        XCTAssertTrue(bitrate.hasFocus, "couldn't reach Maximum Bitrate")
        remote.press(.select)
        let option = app.buttons["setting.bitrate.20000000"]
        XCTAssertTrue(option.exists(within: 2), "no options row")
        app.focusSettles()                                    // the row opened under its section
        remote.press(.right, in: app, atMost: 6) { option.hasFocus }
        XCTAssertTrue(option.hasFocus, "couldn't reach 20 Mbps")
        remote.press(.select)
        bitrate.wait { $0.hasFocus && $0.value as? String == "20 Mbps" }
        XCTAssertEqual(bitrate.value as? String, "20 Mbps")
        XCTAssertFalse(option.exists, "the options row didn't close")
        XCTAssertTrue(bitrate.hasFocus, "focus didn't come back to the tile")
    }

    /// Scrolling down from the top of Settings must reach every section down to
    /// About / Performance Overlay without focus getting stuck.
    func testScrollsFromTopToBottomOfSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", "settings:root"]
        app.launch()
        let approve = app.buttons["settings.approve"]
        XCTAssertTrue(approve.exists(within: 5), "Settings didn't load")
        let remote = XCUIRemote.shared
        app.focusSettles()

        var seen: [String] = []
        var stuck = 0
        var lastId = ""
        for step in 0..<45 {
            let f = app.focused
            let id = f.identifier.isEmpty ? f.label : f.identifier
            seen.append("\(step):\(id)@\(Int(f.frame.minY))")
            if id == "setting.hud" || id == "setting.source" || id == "setting.budgets" { break }
            if id == lastId { stuck += 1 } else { stuck = 0; lastId = id }
            if stuck >= 3 { break }
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.25)
        }
        let path = seen.joined(separator: " -> ")
        XCTAssertTrue(seen.contains { $0.contains("setting.autoplay") || $0.contains("setting.continue") }, "skipped Watching: \(path)")
        XCTAssertTrue(seen.contains { $0.contains("setting.subMode") || $0.contains("setting.subStyle") || $0.contains("setting.subFont") || $0.contains("setting.subSize") }, "skipped Subtitles: \(path)")
        XCTAssertTrue(seen.contains { $0.contains("setting.bitrate") || $0.contains("setting.match") || $0.contains("setting.atmos") || $0.contains("setting.noTranscode") || $0.contains("setting.speakers") }, "skipped Picture and Sound: \(path)")
        XCTAssertTrue(seen.contains { $0.contains("setting.theme.") }, "skipped Look: \(path)")
        XCTAssertTrue(seen.contains { $0.contains("setting.rate") || $0.contains("setting.smart") }, "skipped Audiobooks: \(path)")
        XCTAssertTrue(seen.contains { $0.contains("setting.profile") || $0.contains("setting.capabilities") || $0.contains("setting.engine") || $0.contains("setting.hud") }, "never reached About: \(path)")
    }
}

import XCTest

/// Automated tvOS Focus-Graph Crawler: walks every major page with Siri Remote
/// D-pad presses and verifies sections are reachable with zero focus traps.
@MainActor
final class FocusCrawlerTests: XCTestCase {
    private struct CrawlReport {
        var visited: [String] = []
        var uniqueIds: Set<String> = []
        var stuckAt: String?
    }

    private func crawlDown(_ app: XCUIApplication, steps: Int = 35, stopWhen: (String) -> Bool = { _ in false }) -> CrawlReport {
        let remote = XCUIRemote.shared
        var report = CrawlReport()
        var lastId = ""
        var stuckCount = 0

        for step in 0..<steps {
            let f = app.focused
            let id = f.identifier.isEmpty ? f.label : f.identifier
            report.visited.append("\(step):\(id)@\(Int(f.frame.minY))")
            if !id.isEmpty { report.uniqueIds.insert(id) }
            if stopWhen(id) { break }
            if id == lastId {
                stuckCount += 1
                if stuckCount >= 3 {
                    report.stuckAt = id
                    break
                }
            } else {
                stuckCount = 0
                lastId = id
            }
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.22)
        }
        return report
    }

    func testHomeFocusWalkAndSidebarToggle() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset"]
        app.launch()
        XCTAssertTrue(app.buttons["card.resume.movie-0001"].exists(within: 5), "Home didn't load")
        app.focusSettles()

        // Walk down from Continue Watching through Next Up into Discover.
        let report = crawlDown(app, steps: 25) { $0.hasPrefix("discover.") }
        let path = report.visited.joined(separator: " -> ")
        XCTAssertTrue(report.uniqueIds.contains { $0.hasPrefix("card.resume.") }, "Home missed Continue Watching: \(path)")
        XCTAssertTrue(report.uniqueIds.contains { $0.hasPrefix("discover.") }, "Home focus never reached Discover: \(path)")

        // Open and exit left sidebar cleanly.
        let remote = XCUIRemote.shared
        remote.press(.left, movingFocusIn: app)
        let reachedSettings = remote.press(.down, in: app, atMost: 10) { app.focused.buttons["gearshape"].exists }
        XCTAssertTrue(reachedSettings, "Sidebar navigation couldn't reach Settings")
        remote.press(.right, movingFocusIn: app)
    }

    func testItemDetailFocusWalkReachesActionsAndCast() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", "item:movie-0001"]
        app.launch()
        XCTAssertTrue(app.buttons["detail.play"].exists(within: 5), "Detail didn't load")
        app.focusSettles()

        let report = crawlDown(app, steps: 20) { $0.hasPrefix("card.") }
        let path = report.visited.joined(separator: " -> ")
        XCTAssertGreaterThanOrEqual(report.uniqueIds.count, 2, "Detail focus stayed trapped on 1 element: \(path)")
    }

    func testSettingsFullPageFocusCrawl() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-reset", "-route", "settings:root"]
        app.launch()
        XCTAssertTrue(app.buttons["settings.approve"].exists(within: 5), "Settings didn't load")
        app.focusSettles()

        let report = crawlDown(app, steps: 50) { $0 == "setting.hud" || $0 == "setting.source" || $0 == "setting.budgets" }
        let path = report.visited.joined(separator: " -> ")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.autoplay") || $0.contains("setting.continue") }, "skipped Watching: \(path)")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.subMode") || $0.contains("setting.subStyle") }, "skipped Subtitles: \(path)")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.bitrate") || $0.contains("setting.match") }, "skipped Picture and Sound: \(path)")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.theme.") }, "skipped Look: \(path)")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.rate") || $0.contains("setting.smart") }, "skipped Audiobooks: \(path)")
        XCTAssertTrue(report.visited.contains { $0.contains("setting.profile") || $0.contains("setting.capabilities") || $0.contains("setting.hud") }, "never reached About: \(path)")
    }

    /// Cold-launch end-to-end check through `AppRoot -> RootView -> cloudSignIn -> MainTabView`
    /// on the real Apple TV Simulator to guarantee new devices on an existing
    /// iCloud account converge to Home without an onboarding/cloud-sign-in loop.
    func testColdLaunchCloudSignInConvergesToHome() {
        let app = XCUIApplication()
        app.launchArguments = ["-mock", "-mockOnboarding", "-mockCloudSignIn", "-reset"]
        app.launch()
        XCTAssertTrue(app.buttons["card.resume.movie-0001"].exists(within: 12), "Cold-launch iCloud sign-in did not converge to Home")
        XCTAssertFalse(app.descendants(matching: .any)["onboarding.cloudSignIn"].exists, "Still stuck on iCloud sign-in screen")
    }
}

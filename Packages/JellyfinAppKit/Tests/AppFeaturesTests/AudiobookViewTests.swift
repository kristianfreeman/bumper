#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
import DesignSystem
import SwiftUI
import Testing

extension OnScreen {
    @Suite("Audiobooks")
    struct Audiobooks {
        /// A book's page fits a phone: its Play button is on screen to tap
        /// (it was laid out for the TV, the cover alone wider than a phone).
        @Test func aBookFitsAPhone() async throws {
            let page = Screen(route: "audiobook:book-0", size: Screen.phone)
            let play = try await page.wait(for: "audiobook.play")
            page.snapshot("audiobook-phone")
            #expect(play.frame.maxX <= Screen.phone.width && play.frame.width > 0, "Play is at \(play.frame), off a \(Screen.phone.width)-pt screen")
            let wide = Screen(route: "audiobook:book-0", size: Screen.wide)
            let widePlay = try await wide.wait(for: "audiobook.play")
            wide.snapshot("audiobook-wide")
            #expect(widePlay.frame.maxX <= Screen.wide.width && widePlay.frame.minX > MastheadMetrics.picture, "beside the cover: \(widePlay.frame)")
        }
    }
}
#endif

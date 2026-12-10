import CoreGraphics
import DesignSystem
import JellyfinAPI
import Testing

/// The tokens and the primitives that say things one way: a title's facts,
/// runtimes, truncation.
@Suite("Facts")
struct FactsTests {
    @Test func aFilmsFactsAreInOneOrderWithOneSeparator() {
        var film = BaseItem(id: "f", name: "Heat", kind: .movie)
        film.productionYear = 1995
        film.officialRating = "R"
        film.runTimeTicks = Int64(170 * 60) * 10_000_000
        film.communityRating = 8.26
        film.genres = ["Action", "Crime", "Drama", "Thriller"]
        #expect(Facts.parts(for: film) == ["1995", "R", "2h 50m", "★ 8.3", "Action, Crime, Drama"])
        #expect(Facts.join(Facts.parts(for: film)) == "1995 · R · 2h 50m · ★ 8.3 · Action, Crime, Drama")
    }

    @Test func missingFactsLeaveNoGaps() {
        #expect(Facts.join([nil, "S1 · E4", "", nil, "48m"]) == "S1 · E4 · 48m")
        #expect(Facts.line([nil, ""]) == nil)
        #expect(Facts.join([]) == "")
    }

    @Test func runtimesReadAsHoursAndMinutes() {
        #expect(Facts.runtime(.seconds(48 * 60)) == "48m")
        #expect(Facts.runtime(.seconds(60 * 60)) == "1h 0m")
        #expect(Facts.runtime(.seconds(124 * 60 + 30)) == "2h 4m")
    }

    @Test func namesFileUnderTheLetterTheServerSortsThemBy() {
        #expect(LetterIndex.letter("The Beatles") == "B")
        #expect(LetterIndex.letter("A Tribe Called Quest") == "T")
        #expect(LetterIndex.letter("Ásgeir") == "A")
        #expect(LetterIndex.letter("2Pac") == "#")
        #expect(LetterIndex.letter("The") == "T")
        #expect(LetterIndex.letters.first == "#" && LetterIndex.letters.count == 27)
    }

    @Test func spacingIsOneScale() {
        #expect(Space.steps == Space.steps.sorted())
        #expect(Set(Space.steps).count == Space.steps.count)
        #expect(Radius.small < Radius.medium && Radius.medium < Radius.large)
        #expect(Dim.wash < Dim.trace && Dim.trace < Dim.tertiary && Dim.tertiary < Dim.secondary && Dim.secondary < Dim.strong)
    }
}

#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
import SwiftUI

extension OnScreen {
    /// A title's page is a `Page` with a `TitleMasthead`: Play on the first
    /// screen, on a phone (under the art's band) and on a wide window.
    @Suite("Title page")
    struct TitlePage {
        @Test func playIsOnTheFirstScreenOfAPhone() async throws {
            let page = Screen(route: "item:movie-0001", size: Screen.phone)
            let play = try await page.wait(for: "detail.play")
            #expect(play.frame.minX >= 0 && play.frame.maxX <= Screen.phone.width, "Play is at \(play.frame)")
            #expect(play.frame.maxY <= Screen.phone.height, "Play is below the first screen: \(play.frame)")
        }

        @Test func playIsOnTheFirstScreenOfAWideWindow() async throws {
            let page = Screen(route: "item:movie-0001", size: Screen.wide)
            let play = try await page.wait(for: "detail.play")
            #expect(play.frame.maxY <= Screen.wide.height, "Play is below the first screen: \(play.frame)")
            try await page.wait(forText: "More Like This")
        }
    }
}

/// Now Playing puts the cover beside the controls when there's room across
/// — the TV, an iPad on its side, iPhone Duo open — and over them on a phone.
@Suite("Now Playing's shape")
struct NowPlayingShape {
    @Test func besideWhenThereIsRoomAcross() {
        #expect(MusicNowPlayingView.sideBySide(CGSize(width: 1920, height: 1080)))
        #expect(MusicNowPlayingView.sideBySide(CGSize(width: 760, height: 820)), "iPhone Duo, open")
        #expect(!MusicNowPlayingView.sideBySide(CGSize(width: 393, height: 852)), "a phone")
        #expect(!MusicNowPlayingView.sideBySide(CGSize(width: 820, height: 1180)), "an iPad, upright")
    }
}
#endif

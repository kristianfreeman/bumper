import JellyfinAPI
import Testing
@testable import AppFeatures

/// Find Subtitles: Jellyfin answers the download 204 whatever happened, and
/// says why it failed only in its activity log. What the person is told.
struct SubtitleFailureTests {
    @Test func theActivityEntryIsMatchedToTheItemWithOrWithoutDashes() {
        let entry = ServerActivity(id: 7, type: "SubtitleDownloadFailure", itemId: "0b67cdb86aaaf7b0368cc9a385181e18",
                                   name: "Subtitles failed to download from Open Subtitles for Coma", overview: "Quota exceeded")
        #expect(entry.isAbout(item: "0b67cdb86aaaf7b0368cc9a385181e18"))
        #expect(entry.isAbout(item: "0B67CDB8-6AAA-F7B0-368C-C9A385181E18"))
        #expect(!entry.isAbout(item: "41ad2d917d2cb13c0b9a40b3a1edc06a"))
    }

    @Test func theProvidersWordsComeWithWhatUsuallyFixesThem() {
        let quota = PlayerController.providerFailure("Download limit reached")
        #expect(quota.contains("Download limit reached") && quota.contains("daily download limit"))
        #expect(PlayerController.providerFailure("Response status code does not indicate success: 401 (Unauthorized).").contains("couldn't sign in"))
        #expect(PlayerController.providerFailure("Access to the path '/media/Coma.en.srt' is denied.").contains("saving subtitles with media"))
        #expect(PlayerController.providerFailure("Something odd").contains("Try another"))
        #expect(PlayerController.providerFailure(nil) == "Your server couldn't get it. Try another, or check the subtitle plugin in Jellyfin's dashboard.")
        #expect(PlayerController.providerFailure("  ").hasPrefix("Your server couldn't get it. "))
    }

    @Test func aRefusedDownloadSaysWhoCanFixIt() {
        #expect(PlayerController.downloadFailure(JellyfinError.forbidden).contains("admin"))
        #expect(PlayerController.downloadFailure(JellyfinError.server(status: 500, message: nil)).contains("(500)"))
    }
}

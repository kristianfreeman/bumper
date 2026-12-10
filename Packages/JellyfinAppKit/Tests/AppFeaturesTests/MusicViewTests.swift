#if os(macOS)                    // in-process view tests: the Mac's `swift test`
@testable import AppFeatures
import AppCore
import JellyfinAPI
import PlaybackCore
import SwiftUI
import Testing

extension OnScreen {
    /// Music: the library, an album, and songs running into each other.
    @Suite("Music")
    struct Music {
        @Test func theLibraryHasItsArtistsAndAlbums() async throws {
            let page = Screen(route: "music:view-music")
            try await page.wait(for: "music.row.Artists")
            try await page.wait(for: "music.row.Albums")
            try await page.wait(for: "music.shuffleAll")
            try await page.press("music.row.Albums")
            try await page.wait(for: "album.album-0")
            page.snapshot("music-library")
        }

        /// A phone reads music as lists (Apple Music's way): where to go,
        /// then what's new; artists and genres are lists too.
        @Test func aPhoneHasListsNotRowsOfCovers() async throws {
            let phone = CGSize(width: 402, height: 874)
            let page = Screen(route: "music:view-music", size: phone)
            try await page.wait(for: "music.row.Artists")
            try await page.wait(for: "music.row.Songs")
            try await page.wait(for: "music.shuffleAll")
            page.snapshot("music-phone-library")
            try await page.press("music.row.Artists")
            try await page.wait(for: "music.row.The Test Pattern")
            page.snapshot("music-phone-artists")
        }

        /// Now Playing on a short screen (a phone on a small window, iPhone
        /// Duo folded): the cover gives way, and every control is on screen.
        @Test func nowPlayingFitsAShortScreen() async throws {
            let short = CGSize(width: 390, height: 560)
            let page = Screen(route: "album:album-0", size: short)
            try await page.wait(for: "album.play")
            page.app.playMusic([BaseItem(id: "song-0", name: "Rising", kind: .audio)], from: "Continuous")
            for control in ["music.playPause", "music.next", "music.upNext", "music.shuffle"] {
                let found = try await page.wait(for: control)
                #expect(found.frame.minY >= 0 && found.frame.maxY <= short.height, "\(control) is off screen at \(found.frame)")
            }
            page.snapshot("music-now-playing-short")
            page.app.stopMusic()
        }

        /// The point of the player: the next song is already loaded when this
        /// one ends, so it starts with no gap (muted: nothing is heard).
        @Test func anAlbumPlaysIntoItsNextSongAlreadyBuffered() async throws {
            let page = Screen(route: "album:album-0", http: true)
            try await page.wait(for: "song.2")
            page.snapshot("music-album")
            try await page.press("album.play")
            try await page.waitUntil("playing") { (page.app.music?.position ?? 0) > 0.2 }
            let player = try #require(page.app.music)
            #expect(player.queue.entries.map(\.track.name) == ["Rising", "Still Rising", "Summit"])
            try await page.waitUntil("into the second song") { player.queue.index == 1 }
            #expect((player.bufferedAtLastChange ?? 0) > 1, "the second song wasn't loaded ahead")
            try await page.waitUntil("playing on") { player.position > 0.2 }
            #expect(player.current?.name == "Still Rising" && player.isPlaying)
            page.snapshot("music-album-playing")
            page.app.showsMusic = true
            try await page.wait(for: "music.playPause")
            page.snapshot("music-now-playing")
            page.app.stopMusic()
        }

        /// Download: the album's songs come down, each is marked, the library
        /// leads with them, and they play from this device.
        @Test func anAlbumDownloadsAndPlaysFromTheDevice() async throws {
            let page = Screen(route: "album:album-0", http: true)
            let store = try #require(page.app.downloads)
            try await page.wait(for: "song.2")
            try await page.press("album.download")
            try await page.waitUntil("downloaded") { store.songs(album: "album-0").count == 3 }
            page.snapshot("music-album-downloaded")
            try await page.press("album.play")
            try await page.waitUntil("playing") { (page.app.music?.position ?? 0) > 0.2 }
            page.app.stopMusic()
            store.remove(store.songs.map(\.id))
        }
    }
}
#endif

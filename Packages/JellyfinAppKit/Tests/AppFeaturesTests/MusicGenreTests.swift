import Testing
@testable import AppFeatures

/// Genres from old tags come as ID3 numbers: shown by name, or not at all.
struct MusicGenreTests {
    @Test func numberedGenresGetTheirNames() {
        #expect(MusicGenre.name("3") == "Dance")
        #expect(MusicGenre.name("(13)") == "Pop")
        #expect(MusicGenre.name("18") == "Techno")
        #expect(MusicGenre.name("Shoegaze") == "Shoegaze")
        #expect(MusicGenre.name("999") == nil)
        #expect(MusicGenre.name("") == nil)
    }
}

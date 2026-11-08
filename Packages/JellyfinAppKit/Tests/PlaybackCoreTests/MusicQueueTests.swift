import Testing
@testable import PlaybackCore

/// Songs in order, the next ones loaded ahead (for gapless), shuffle,
/// repeat, Play Next and Add to Queue.
struct MusicQueueTests {
    /// Same numbers every run.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func tracks(_ q: MusicQueue<String>) -> [String] { q.entries.map(\.track) }

    @Test func theNextSongsAreLoadedAheadAndRepeatChangesWhich() {
        var q = MusicQueue(["a", "b", "c"], start: 1)
        #expect(q.upcoming(2).map(\.track) == ["c"])
        q.repeatMode = .all
        #expect(q.upcoming(2).map(\.track) == ["c", "a"])
        q.repeatMode = .one
        #expect(q.upcoming(2).map(\.track) == ["b", "b"])
        let again = q.advance()
        #expect(again && q.current?.track == "b")            // Repeat One plays it again…
        let moved = q.skipForward()
        #expect(moved && q.current?.track == "c")            // …but Next still moves on
        q.repeatMode = .off
        let pastEnd = q.advance(), nextAtEnd = q.skipForward()
        #expect(!pastEnd && !nextAtEnd && q.current?.track == "c")  // the end: stays on the last song
        #expect(MusicQueue(["solo"]).upcoming(2).isEmpty)
        var solo = MusicQueue(["solo"])
        solo.repeatMode = .all
        #expect(solo.upcoming(2).map(\.track) == ["solo", "solo"])  // a one-song queue loops
    }

    @Test func shuffleKeepsTheSongPlayingAndOffGoesBackToTheOrder() {
        var g = Seeded(state: 7)
        var q = MusicQueue(Array("abcdefgh").map(String.init), start: 3)
        q.setShuffled(true, using: &g)
        #expect(q.current?.track == "d" && q.index == 0)
        #expect(Set(tracks(q)) == Set(Array("abcdefgh").map(String.init)))
        #expect(tracks(q) != Array("dabcefgh").map(String.init))
        q.skipForward()
        let playing = q.current!.track
        q.setShuffled(false)
        #expect(tracks(q) == Array("abcdefgh").map(String.init))
        #expect(q.current?.track == playing)

        var started = MusicQueue(["a", "b", "c", "d"], shuffled: true, using: &g)
        #expect(started.isShuffled && started.index == 0 && started.entries.count == 4)
        started.setShuffled(false)
        #expect(tracks(started) == ["a", "b", "c", "d"])
    }

    @Test func playNextGoesRightAfterTheCurrentSongShuffledOrNot() {
        var g = Seeded(state: 1)
        var q = MusicQueue(["a", "b", "c", "d"], start: 1)
        q.playNext(["x", "y"])
        q.add(["z"])
        #expect(tracks(q) == ["a", "b", "x", "y", "c", "d", "z"])
        #expect(q.upcoming(2).map(\.track) == ["x", "y"])

        q.setShuffled(true, using: &g)
        q.playNext(["n"])
        #expect(q.upNext.first?.track == "n")
        q.setShuffled(false)
        #expect(tracks(q) == ["a", "b", "n", "x", "y", "c", "d", "z"])
        #expect(q.current?.track == "b")
    }

    @Test func theSameSongTwiceIsTwoEntriesAndRemovingOneLeavesTheOther() {
        var q = MusicQueue(["a", "b"])
        q.add(["a"])
        let ids = q.entries.map(\.id)
        #expect(Set(ids).count == 3)
        q.skipForward()
        q.remove(id: ids[0])                                  // before the one playing
        #expect(tracks(q) == ["b", "a"] && q.current?.track == "b")
        q.remove(id: q.current!.id)                           // the one playing stays
        #expect(q.entries.count == 2)
        let jumped = q.jump(to: ids[2])
        #expect(jumped && q.current?.track == "a")
        let back = q.skipBack()
        #expect(back && q.current?.track == "b")
        let pastStart = q.skipBack()
        #expect(!pastStart)
    }
}

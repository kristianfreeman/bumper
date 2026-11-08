/// What music plays, in order: the songs, which one is playing, shuffle and
/// repeat, and songs added to play next or later.
///
/// The player keeps the next few songs (`upcoming`) loaded behind the one
/// playing, so one runs into the next with no gap. Every change here can
/// change those songs, so the player asks again after each one.
///
/// The same song can be in the queue twice. Each entry has its own `id`, so
/// the player can tell them apart.
public struct MusicQueue<Track: Sendable & Equatable>: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: Int
        public var track: Track
    }

    public enum Repeat: String, Sendable, CaseIterable, Codable {
        case off, all, one

        /// Off → All → One → Off: what the Repeat button does.
        public var next: Repeat {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    /// In play order (shuffled, when shuffle is on).
    public private(set) var entries: [Entry]
    /// The entry playing, in `entries`.
    public private(set) var index: Int
    public var repeatMode: Repeat = .off
    /// The order before shuffle was turned on (nil: not shuffled).
    private var unshuffled: [Entry]?
    private var lastId: Int

    public var isShuffled: Bool { unshuffled != nil }
    public var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    public var isEmpty: Bool { entries.isEmpty }

    /// - Parameters:
    ///   - start: the song to start on.
    ///   - shuffled: start on a random song (or `start`, if given) with the rest in random order.
    public init(_ tracks: [Track], start: Int? = nil, shuffled: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        self.init(tracks, start: start, shuffled: shuffled, using: &generator)
    }

    public init(_ tracks: [Track], start: Int? = nil, shuffled: Bool = false, using generator: inout some RandomNumberGenerator) {
        entries = tracks.enumerated().map { Entry(id: $0.offset, track: $0.element) }
        lastId = tracks.count - 1
        index = min(max(0, start ?? 0), max(0, tracks.count - 1))
        if shuffled {
            if start == nil, !entries.isEmpty { index = Int.random(in: entries.indices, using: &generator) }
            shuffle(using: &generator)
        }
    }

    // MARK: Order

    /// What plays after the entry at `i` when it ends by itself: the same
    /// one on Repeat One, the first after the last on Repeat All, else
    /// nothing after the last.
    public func indexAfter(_ i: Int) -> Int? {
        guard !entries.isEmpty else { return nil }
        if repeatMode == .one { return i }
        if i + 1 < entries.count { return i + 1 }
        return repeatMode == .all ? 0 : nil
    }

    /// The `count` entries that will play after the current one, in order:
    /// what the player loads ahead. Repeat One repeats the current one;
    /// Repeat All goes round (a short queue comes round more than once).
    public func upcoming(_ count: Int) -> [Entry] {
        var out: [Entry] = []
        var i = index
        while out.count < count, let next = indexAfter(i) {
            out.append(entries[next])
            if repeatMode == .one { continue }
            i = next
        }
        return out
    }

    /// The entries after the current one, as Up Next lists them.
    public var upNext: ArraySlice<Entry> { entries.isEmpty ? [] : entries[(index + 1)...] }

    // MARK: Moving

    /// The current song ended by itself. false: nothing plays after it (the
    /// queue stays on the last song).
    @discardableResult
    public mutating func advance() -> Bool {
        guard let next = indexAfter(index) else { return false }
        index = next
        return true
    }

    /// Next: the next song, even on Repeat One. false at the end (unless on Repeat All).
    @discardableResult
    public mutating func skipForward() -> Bool {
        guard !entries.isEmpty else { return false }
        if index + 1 < entries.count { index += 1; return true }
        guard repeatMode != .off else { return false }
        index = 0
        return true
    }

    /// Previous: the song before (the last one, from the first, on Repeat).
    /// false: at the first already.
    @discardableResult
    public mutating func skipBack() -> Bool {
        guard !entries.isEmpty else { return false }
        if index > 0 { index -= 1; return true }
        guard repeatMode != .off else { return false }
        index = entries.count - 1
        return true
    }

    /// Play this entry now (picked from Up Next).
    @discardableResult
    public mutating func jump(to id: Int) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        index = i
        return true
    }

    // MARK: Changing

    /// Songs to play right after the current one, in this order.
    public mutating func playNext(_ tracks: [Track]) {
        let new = make(tracks)
        let at = entries.isEmpty ? 0 : index + 1
        entries.insert(contentsOf: new, at: at)
        if var original = unshuffled {
            // Unshuffled later, they still come right after the current one.
            let current = original.firstIndex { $0.id == self.current?.id } ?? (original.count - 1)
            original.insert(contentsOf: new, at: min(original.count, current + 1))
            unshuffled = original
        }
    }

    /// Songs to play after everything else.
    public mutating func add(_ tracks: [Track]) {
        let new = make(tracks)
        entries += new
        unshuffled? += new
    }

    /// Take an entry out of the queue. The one playing can't be removed.
    public mutating func remove(id: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }), i != index else { return }
        entries.remove(at: i)
        if i < index { index -= 1 }
        unshuffled?.removeAll { $0.id == id }
    }

    /// Shuffle on: the current song stays playing and the rest are put in a
    /// random order. Off: back to the order they were in, carrying on from
    /// the current song.
    public mutating func setShuffled(_ on: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(on, using: &generator)
    }

    public mutating func setShuffled(_ on: Bool, using generator: inout some RandomNumberGenerator) {
        guard on != isShuffled else { return }
        if on {
            shuffle(using: &generator)
        } else if let original = unshuffled {
            let id = current?.id
            entries = original
            index = original.firstIndex { $0.id == id } ?? 0
            unshuffled = nil
        }
    }

    private mutating func shuffle(using generator: inout some RandomNumberGenerator) {
        unshuffled = entries
        guard let playing = current else { return }
        var rest = entries
        rest.remove(at: index)
        rest.shuffle(using: &generator)
        entries = [playing] + rest
        index = 0
    }

    private mutating func make(_ tracks: [Track]) -> [Entry] {
        tracks.map { track in
            lastId += 1
            return Entry(id: lastId, track: track)
        }
    }
}

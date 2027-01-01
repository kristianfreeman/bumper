import Foundation
import JellyfinAPI
@testable import PlaybackCore
import Synchronization
import Testing

/// The safety net under VLCKit's ASS rendering: when it trips, and for what.
@Suite("Memory guard")
struct MemoryGuardTests {
    static let mb = 1_048_576

    /// A reading that walks through `megabytes`, then stays on the last.
    final class Readings: Sendable {
        let megabytes: [Int?]
        let taken = Mutex(0)
        init(_ megabytes: [Int?]) { self.megabytes = megabytes }

        var reading: @Sendable () -> Int? {
            { [self] in
                let i = taken.withLock { n in defer { n += 1 }; return min(n, megabytes.count - 1) }
                return megabytes[i].map { $0 * MemoryGuardTests.mb }
            }
        }
    }

    static func stream(_ codec: String?) -> MediaStream { MediaStream(index: 2, type: .subtitle, codec: codec) }

    @Test func theThresholdIsASixthOfTheDevicesMemoryWithinBounds() {
        let gb: UInt64 = 1_073_741_824
        #expect(MemoryGuard.threshold(physicalMemory: 3 * gb) == 512 * Self.mb, "a 2017 Apple TV 4K: 512 MB")
        #expect(MemoryGuard.threshold(physicalMemory: 1 * gb) == 320 * Self.mb)
        #expect(MemoryGuard.threshold(physicalMemory: 16 * gb) == 768 * Self.mb)
        #expect(MemoryGuard.threshold(physicalMemory: 3 * gb, override: 100_000) == 100_000 * Self.mb, "-memoryGuardAt")
        #expect(MemoryGuard.interval == .milliseconds(250), "four times a second")
    }

    @Test func itTripsOnceWhenWhatsLeftFallsUnderTheThreshold() {
        var memory = MemoryGuard(threshold: 400 * Self.mb, available: Readings([900, 500, 300, 100, 50]).reading)
        #expect(memory.sample() == nil)
        #expect(memory.sample() == nil)
        #expect(memory.sample() == 300 * Self.mb)
        #expect(memory.hasTripped)
        #expect(memory.sample() == nil && memory.sample() == nil, "once per item")
        #expect(memory.samples == 3, "no more readings once tripped")
    }

    @Test func noReadingNeverTrips() {
        var memory = MemoryGuard(threshold: 400 * Self.mb, available: { nil })
        for _ in 0..<5 { #expect(memory.sample() == nil) }
        #expect(!memory.hasTripped)
    }

    @Test func itCoversOnlyASSAndSSAThatVLCKitDraws() {
        #expect(MemoryGuard.covers(Self.stream("ass"), engine: .vlc, rendersSubtitles: true))
        #expect(MemoryGuard.covers(Self.stream("SSA"), engine: .vlc, rendersSubtitles: true))
        #expect(!MemoryGuard.covers(Self.stream("subrip"), engine: .vlc, rendersSubtitles: true), "plain text")
        #expect(!MemoryGuard.covers(Self.stream("pgssub"), engine: .vlc, rendersSubtitles: true), "bitmaps")
        #expect(!MemoryGuard.covers(Self.stream("ass"), engine: .native, rendersSubtitles: false), "AVPlayer: the overlay draws")
        #expect(!MemoryGuard.covers(Self.stream("ass"), engine: .vlc, rendersSubtitles: false))
        #expect(!MemoryGuard.covers(nil, engine: .vlc, rendersSubtitles: true), "subtitles off")
    }

    @Test func itSamplesOnlyWhileCoveredAndStopsAtTheTrip() async {
        let readings = Readings([900, 900, 100])
        var memory = MemoryGuard(threshold: 400 * Self.mb, available: readings.reading)
        var ticks = 0
        let left = await memory.watch(every: .milliseconds(1)) {
            ticks += 1
            return ticks > 3                       // another track for the first three ticks
        }
        #expect(left == 100 * Self.mb)
        #expect(readings.taken.withLock { $0 } == 3,"read only once covered, until it tripped")
        #expect(ticks == 6)
    }

    @Test func theWatchEndsWhenThePlayerHasGone() async {
        var memory = MemoryGuard(threshold: 400 * Self.mb, available: { 100 * Self.mb })
        #expect(await memory.watch(every: .milliseconds(1)) { nil } == nil)
        #expect(memory.samples == 0)
    }

    @Test func aCancelledWatchEndsWithoutTripping() async {
        let task = Task {
            var memory = MemoryGuard(threshold: 400 * Self.mb, available: { 900 * Self.mb })
            return await memory.watch(every: .milliseconds(1)) { true }
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func playbackMemoryGuardThresholdsScaleSafelyAcrossDevices() {
        let gb: UInt64 = 1_073_741_824
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 2 * gb, isCompactMobile: false) == 256 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 3 * gb, isCompactMobile: false) == 384 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 4 * gb, isCompactMobile: false) == 512 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 16 * gb, isCompactMobile: false) == 512 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 2 * gb, isCompactMobile: true) == 256 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultTrimThreshold(physicalMemory: 4 * gb, isCompactMobile: true) == 320 * Self.mb)

        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 1 * gb, isCompactMobile: false) == 160 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 3 * gb, isCompactMobile: false) == 256 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 4 * gb, isCompactMobile: false) == 320 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 16 * gb, isCompactMobile: false) == 320 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 1 * gb, isCompactMobile: true) == 112 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 2 * gb, isCompactMobile: true) == 128 * Self.mb)
        #expect(PlaybackMemoryGuard.defaultEscapeThreshold(physicalMemory: 4 * gb, isCompactMobile: true) == 192 * Self.mb)
    }

    @Test func playbackMemoryGuardTrimsWaitsForSettleThenEscapesVLCAfterSustainedCriticalPressure() {
        let readings = Readings([900, 400, 200, 190, 180, 170, 160, 150])
        var guardState = PlaybackMemoryGuard(
            trimThreshold: 500 * Self.mb,
            escapeThreshold: 250 * Self.mb,
            trimCooldown: .seconds(30),
            postTrimSettle: .seconds(3),
            criticalSamplesRequired: 3,
            available: readings.reading
        )
        let t0 = ContinuousClock.now
        #expect(guardState.sample(now: t0, engine: .vlc, isASSActive: false) == .none)
        // First drop under trimThreshold -> stage 1 cache flush.
        #expect(guardState.sample(now: t0 + .seconds(1), engine: .vlc, isASSActive: false) == .trimCaches(leftBytes: 400 * Self.mb))
        // During postTrimSettle (< 3 s after trim), critical samples do not escalate yet.
        #expect(guardState.sample(now: t0 + .seconds(2), engine: .vlc, isASSActive: false) == .none)
        #expect(guardState.sample(now: t0 + .seconds(3), engine: .vlc, isASSActive: false) == .none)
        // After postTrimSettle (>= 3 s), 3 consecutive critical samples trigger escapeVLC once.
        #expect(guardState.sample(now: t0 + .seconds(4), engine: .vlc, isASSActive: false) == .none)
        #expect(guardState.sample(now: t0 + .seconds(5), engine: .vlc, isASSActive: false) == .none)
        #expect(guardState.sample(now: t0 + .seconds(6), engine: .vlc, isASSActive: false) == .escapeVLC(leftBytes: 160 * Self.mb))
        #expect(guardState.hasEscaped)
        // Never escapes a second time.
        #expect(guardState.sample(now: t0 + .seconds(7), engine: .vlc, isASSActive: false) == .none)
    }

    @Test func playbackMemoryGuardDeferringWhenASSIsActivePausedBackgroundedOrNativeEngine() {
        let readings = Readings([400, 150, 140, 130, 120, 110, 100])
        var guardState = PlaybackMemoryGuard(
            trimThreshold: 500 * Self.mb,
            escapeThreshold: 250 * Self.mb,
            trimCooldown: .seconds(30),
            postTrimSettle: .seconds(1),
            criticalSamplesRequired: 2,
            available: readings.reading
        )
        let t0 = ContinuousClock.now
        #expect(guardState.sample(now: t0, engine: .vlc, isASSActive: true) == .trimCaches(leftBytes: 400 * Self.mb))
        // While ASS is active, ASS MemoryGuard owns subtitle swap; escapeVLC waits.
        #expect(guardState.sample(now: t0 + .seconds(2), engine: .vlc, isASSActive: true) == .none)
        #expect(guardState.sample(now: t0 + .seconds(3), engine: .vlc, isASSActive: true) == .none)
        // Paused or backgrounded playback must never auto-escape / unpause.
        #expect(guardState.sample(now: t0 + .seconds(4), engine: .vlc, isASSActive: false, isPaused: true) == .none)
        #expect(guardState.sample(now: t0 + .seconds(5), engine: .vlc, isASSActive: false, isBackgrounded: true) == .none)
        // Native engine never triggers escapeVLC.
        #expect(guardState.sample(now: t0 + .seconds(6), engine: .native, isASSActive: false) == .none)
        #expect(!guardState.hasEscaped)
    }
}

public import Foundation
public import JellyfinAPI
#if !os(macOS)
import os
#endif

/// The safety net under VLCKit's ASS/SSA rendering. Heavy typesetting and
/// karaoke make libass's caches grow without bound (an anime episode took
/// the Mac from ~380 MB to ~1.8 GB in two minutes), and on a 2017 Apple TV
/// 4K the system ended the app — no crash, no report. While VLCKit draws
/// ASS, memory is sampled four times a second; once what's left falls under
/// `threshold`, it trips (once per item) and the player swaps to plain
/// subtitles drawn by the app.
public struct MemoryGuard: Sendable {
    /// Four samples a second: the opening song of a typeset episode grew
    /// ~550 MB in 2 s on the Mac (more at the TV's 4K), and letting go of
    /// the track stops the growth but doesn't give memory back, so the trip
    /// has to come early.
    public static let interval: Duration = .milliseconds(250)

    /// Bytes left before the system ends the app (nil: can't tell).
    public let available: @Sendable () -> Int?
    /// Trip when fewer bytes than this are left.
    public let threshold: Int
    public private(set) var hasTripped = false
    /// Readings taken (tests).
    public private(set) var samples = 0

    public init(threshold: Int = MemoryGuard.threshold(), available: @escaping @Sendable () -> Int? = AvailableMemory.now) {
        self.threshold = threshold
        self.available = available
    }

    /// 512 MB of headroom on a 3 GB Apple TV 4K (a sixth of the device's
    /// memory): a second or more of the steepest growth seen, before the
    /// jetsam limit, without tripping on a 2 GB phone that runs closer to it
    /// all the time; never under 320 MB nor over 768 MB. `override` is `-memoryGuardAt <MB>` (a
    /// very high one trips at once: for checking the swap on a device).
    public static func threshold(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                                 override megabytes: Int? = nil) -> Int {
        if let megabytes, megabytes > 0 { return megabytes * 1_048_576 }
        let sixth = Int(physicalMemory / 6)
        return min(max(sixth, 320 * 1_048_576), 768 * 1_048_576)
    }

    /// Only what libass draws: an ASS/SSA track VLCKit renders. Plain text
    /// (SRT, WebVTT) and bitmaps (PGS) don't grow like it.
    public static func covers(_ stream: MediaStream?, engine: EngineKind, rendersSubtitles: Bool) -> Bool {
        guard engine == .vlc, rendersSubtitles, let codec = stream?.codec?.lowercased() else { return false }
        return ["ass", "ssa"].contains(codec)
    }

    /// One reading. Returns what was left the one time it trips; nil
    /// otherwise (and every time after).
    public mutating func sample() -> Int? {
        guard !hasTripped else { return nil }
        samples += 1
        guard let left = available(), left < threshold else { return nil }
        hasTripped = true
        return left
    }

    /// Samples every `interval` while `covered()` says the item is drawing
    /// ASS through VLCKit, until it trips (returning what was left), the
    /// task is cancelled or `covered()` is nil (the player's gone). Runs on
    /// the caller's actor (`covered` reads the player).
    public mutating func watch(every interval: Duration = MemoryGuard.interval, isolation: isolated (any Actor)? = #isolation,
                               covered: () -> Bool?) async -> Int? {
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let drawing = covered() else { return nil }
            if drawing, let left = sample() { return left }
        }
        return nil
    }
}

/// How much memory the app has left before the system ends it.
public enum AvailableMemory {
    /// The TV, iPhone and iPad: what jetsam allows, less what's in use. The
    /// Mac has no jetsam (it compresses and swaps): there, and where the
    /// system reports no limit (a simulator), a fixed 4 GB budget less the
    /// app's footprint — so the Mac keeps ASS until something runs away
    /// (the 1.8 GB episode doesn't trip it), and a forced threshold still
    /// works everywhere.
    public static let fallbackBudget = 4 * 1_073_741_824

    @Sendable public static func now() -> Int? {
        #if !os(macOS) && !targetEnvironment(simulator)
        // On real iOS/tvOS hardware, `os_proc_available_memory()` returns `0`
        // when the process has reached or exceeded its Jetsam limit — never
        // fall through to a synthetic 4 GiB budget in that state.
        return Int(os_proc_available_memory())
        #else
        #if !os(macOS)
        let left = os_proc_available_memory()
        if left > 0 { return left }
        #endif
        return footprint().map { fallbackBudget - $0 }
        #endif
    }

    /// The app's physical footprint (what jetsam and Activity Monitor count).
    public static func footprint() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : nil
    }
}

/// Two-stage Jetsam / OOM defense for **all** active playback (not only ASS
/// subtitles). Samples `AvailableMemory.now()` at 1 Hz:
/// 1. Under `trimThreshold`: flushes in-memory image/content/thumbnail caches
///    (at most once every `trimCooldown`).
/// 2. After `postTrimSettle` has elapsed so freed caches can be reclaimed, if
///    headroom stays under `escapeThreshold` for `criticalSamplesRequired`
///    consecutive active (non-paused, non-backgrounded) readings on VLCKit
///    (and not handled by the ASS guard): escapes VLCKit once (handing off to
///    out-of-process native AVPlayer HLS or recycling VLC) before Jetsam kills
///    the app cold.
public struct PlaybackMemoryGuard: Sendable {
    public enum Action: Sendable, Equatable {
        case none
        case trimCaches(leftBytes: Int)
        case escapeVLC(leftBytes: Int)
    }

    public let trimThreshold: Int
    public let escapeThreshold: Int
    public let trimCooldown: Duration
    public let postTrimSettle: Duration
    public let criticalSamplesRequired: Int
    public let available: @Sendable () -> Int?

    public private(set) var lastTrimAt: ContinuousClock.Instant?
    public private(set) var hasEscaped = false
    private var consecutiveCritical = 0

    public init(
        trimThreshold: Int = PlaybackMemoryGuard.defaultTrimThreshold(),
        escapeThreshold: Int = PlaybackMemoryGuard.defaultEscapeThreshold(),
        trimCooldown: Duration = .seconds(30),
        postTrimSettle: Duration = .seconds(3),
        criticalSamplesRequired: Int = PlaybackMemoryGuard.defaultCriticalSamplesRequired,
        available: @escaping @Sendable () -> Int? = AvailableMemory.now
    ) {
        self.trimThreshold = trimThreshold
        self.escapeThreshold = escapeThreshold
        self.trimCooldown = trimCooldown
        self.postTrimSettle = postTrimSettle
        self.criticalSamplesRequired = max(1, criticalSamplesRequired)
        self.available = available
    }

    #if os(iOS)
    public static let defaultCriticalSamplesRequired = 5
    #else
    public static let defaultCriticalSamplesRequired = 3
    #endif

    /// iOS runs closer to system-wide Jetsam headroom than single-app tvOS, so
    /// keep iOS bounds tighter (`192–320 MiB` trim; `112–192 MiB` escape) and
    /// tvOS/macOS at `256–512 MiB` trim / `160–320 MiB` escape.
    public static func defaultTrimThreshold(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        isCompactMobile: Bool = {
            #if os(iOS)
            return true
            #else
            return false
            #endif
        }()
    ) -> Int {
        let eighth = Int(physicalMemory / 8)
        if isCompactMobile {
            return min(max(eighth, 192 * 1_048_576), 320 * 1_048_576)
        }
        return min(max(eighth, 256 * 1_048_576), 512 * 1_048_576)
    }

    public static func defaultEscapeThreshold(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        isCompactMobile: Bool = {
            #if os(iOS)
            return true
            #else
            return false
            #endif
        }()
    ) -> Int {
        if isCompactMobile {
            let sixteenth = Int(physicalMemory / 16)
            return min(max(sixteenth, 112 * 1_048_576), 192 * 1_048_576)
        }
        let twelfth = Int(physicalMemory / 12)
        return min(max(twelfth, 160 * 1_048_576), 320 * 1_048_576)
    }

    public mutating func sample(
        now: ContinuousClock.Instant = .now,
        engine: EngineKind,
        isASSActive: Bool,
        isPaused: Bool = false,
        isBackgrounded: Bool = false
    ) -> Action {
        guard let left = available() else {
            consecutiveCritical = 0
            return .none
        }

        // Stage 1 (initial trim): always give cache reclamation a chance first.
        if left < trimThreshold, lastTrimAt == nil {
            lastTrimAt = now
            consecutiveCritical = 0
            return .trimCaches(leftBytes: left)
        }

        // Stage 2: sustained critical pressure during active VLC playback after
        // the initial cache trim has had `postTrimSettle` to reclaim memory.
        // Checked before repeat Stage 1 trims so a 30 s cooldown expiring never
        // resets `consecutiveCritical` and delays escape.
        if engine == .vlc, !isASSActive, !isPaused, !isBackgrounded, !hasEscaped,
           let trimmedAt = lastTrimAt, trimmedAt.duration(to: now) >= postTrimSettle,
           left < escapeThreshold {
            consecutiveCritical += 1
            if consecutiveCritical >= criticalSamplesRequired {
                hasEscaped = true
                consecutiveCritical = 0
                return .escapeVLC(leftBytes: left)
            }
        } else if left >= escapeThreshold || engine != .vlc || isASSActive || isPaused || isBackgrounded {
            consecutiveCritical = 0
        }

        // Stage 1 (repeat trim on cooldown when not currently escalating Stage 2).
        if left < trimThreshold, consecutiveCritical == 0,
           let trimmedAt = lastTrimAt, trimmedAt.duration(to: now) >= trimCooldown {
            lastTrimAt = now
            return .trimCaches(leftBytes: left)
        }

        return .none
    }
}

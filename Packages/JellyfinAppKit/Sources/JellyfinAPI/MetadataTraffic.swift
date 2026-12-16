public import Foundation
import Synchronization

/// What the server is asked for, in order: a page's metadata (what you just
/// opened) before pictures. Every `JellyfinClient.send` is counted here; the
/// image pipeline reads it, and while metadata is on its way it starts fewer
/// picture fetches and no prefetches, so a page you tap into isn't stuck
/// behind a screenful of artwork the server is still resizing.
public final class MetadataTraffic: Sendable {
    public static let shared = MetadataTraffic()

    /// True inside background/speculative work (Discover fills, library counts,
    /// prefetches, search index refreshes) so those requests never throttle
    /// visible on-screen artwork in `FetchGate`.
    @TaskLocal public static var isBackground = false

    public static func asBackground<T>(_ body: () async throws -> T) async rethrows -> T {
        try await $isBackground.withValue(true, operation: body)
    }

    private struct State {
        var inFlight = 0
        var onQuiet: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    public init() {}

    /// Metadata is on its way.
    public var isBusy: Bool { state.withLock { $0.inFlight > 0 } }

    /// Called (off the main thread) each time the last metadata request ends.
    public func whenQuiet(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.onQuiet = action }
    }

    public func begin() { state.withLock { $0.inFlight += 1 } }

    public func end() {
        let quiet = state.withLock { s -> (@Sendable () -> Void)? in
            s.inFlight = max(0, s.inFlight - 1)
            return s.inFlight == 0 ? s.onQuiet : nil
        }
        quiet?()
    }
}

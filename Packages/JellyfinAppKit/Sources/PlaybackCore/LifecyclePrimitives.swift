/// Single-shot non-throwing continuation holder for `@MainActor` playback
/// lifecycles. Automatically resumes with `fallback` if overwritten, cancelled,
/// or deallocated so Swift continuation misuse traps are impossible by design.
@MainActor
public final class PendingContinuation<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private let fallback: Value

    public init(fallback: Value) {
        self.fallback = fallback
    }

    public var isPending: Bool { continuation != nil }

    public func store(_ continuation: CheckedContinuation<Value, Never>) {
        if let previous = self.continuation {
            self.continuation = nil
            previous.resume(returning: fallback)
        }
        self.continuation = continuation
    }

    @discardableResult
    public func resume(returning value: Value) -> Bool {
        guard let c = continuation else { return false }
        continuation = nil
        c.resume(returning: value)
        return true
    }

    @discardableResult
    public func cancel() -> Bool {
        resume(returning: fallback)
    }

    isolated deinit {
        continuation?.resume(returning: fallback)
    }
}

/// Single-shot throwing continuation holder for `@MainActor` playback
/// lifecycles. Automatically resumes with `CancellationError` if overwritten,
/// cancelled, or deallocated.
@MainActor
public final class PendingThrowingContinuation<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?

    public init() {}

    public var isPending: Bool { continuation != nil }

    public func store(_ continuation: CheckedContinuation<Value, any Error>) {
        if let previous = self.continuation {
            self.continuation = nil
            previous.resume(throwing: CancellationError())
        }
        self.continuation = continuation
    }

    @discardableResult
    public func resume(returning value: Value) -> Bool {
        guard let c = continuation else { return false }
        continuation = nil
        c.resume(returning: value)
        return true
    }

    @discardableResult
    public func resume(throwing error: any Error) -> Bool {
        guard let c = continuation else { return false }
        continuation = nil
        c.resume(throwing: error)
        return true
    }

    @discardableResult
    public func cancel() -> Bool {
        resume(throwing: CancellationError())
    }

    isolated deinit {
        continuation?.resume(throwing: CancellationError())
    }
}

/// Pure transition rules for remote playback fallback and recovery so
/// cancellation and double-failure edge cases cannot drift across controllers.
public enum RemoteFallbackPolicy {
    /// Whether a failed `load()` on remote VLC direct play should automatically
    /// fall back to server HLS transcoding (`AVPlayer`).
    ///
    /// Never triggers on cancellation or after playback has already stopped.
    public static func shouldFallbackToTranscode(
        error: any Error,
        engineKind: EngineKind,
        planMethod: PlayMethod,
        isOnLocalNetwork: Bool,
        allowsTranscoding: Bool,
        isStopped: Bool
    ) -> Bool {
        guard !isStopped, !(error is CancellationError) else { return false }
        return engineKind == .vlc && planMethod == .directPlay && !isOnLocalNetwork && allowsTranscoding
    }

    /// Whether an `AVPlayer` runtime failure should switch over to `VLCKit`.
    /// Never bounces back to raw VLC direct play after we already fell back
    /// from remote VLC direct play to server HLS.
    public static func shouldSwitchNativeFailureToVLC(fellBackToTranscode: Bool) -> Bool {
        !fellBackToTranscode
    }

    /// Whether selecting an ASS/bitmap subtitle on `AVPlayer` may hand off to
    /// `VLCKit`. Never bounces back to raw VLC direct play after we already
    /// fell back to server HLS.
    public static func shouldSwitchSubtitleToVLC(fellBackToTranscode: Bool) -> Bool {
        !fellBackToTranscode
    }
}

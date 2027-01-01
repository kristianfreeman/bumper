import Darwin
import Foundation
import Synchronization

/// Captures fatal POSIX signals (`SIGABRT`, `SIGSEGV`, `SIGBUS`, `SIGILL`,
/// `SIGTRAP`, `SIGFPE`) and uncaught Objective-C exceptions into
/// `TraceFile.crashSignalLogURL` using async-signal-safe I/O and pre-allocated
/// buffers, then lets Apple's native crash reporter capture the full `.ips`.
public enum CrashTrap {
    private static let installed = Atomic<Bool>(false)
    private static let handlingSignal = Atomic<Bool>(false)
    private static let maxFrames = 48

    /// Pre-allocated C path and backtrace buffer written once during `install()`
    /// so `bumperSignalHandler` performs zero heap allocations on crash.
    nonisolated(unsafe) private static var signalLogPathC: UnsafePointer<CChar>?
    nonisolated(unsafe) private static var frameBuffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    nonisolated(unsafe) private static var previousExceptionHandler: (@convention(c) (NSException) -> Void)?

    public static func install() {
        // Never intercept signals inside XCTest / Swift Testing runners.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              ProcessInfo.processInfo.environment["SWIFT_TESTING_ENABLED"] == nil else { return }
        let (exchanged, _) = installed.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing)
        guard exchanged else { return }

        try? FileManager.default.createDirectory(at: TraceFile.directory, withIntermediateDirectories: true)
        let path = TraceFile.crashSignalLogURL.path
        if let dup = unsafe strdup(path) {
            unsafe signalLogPathC = UnsafePointer(dup)
        }
        let buf = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxFrames)
        unsafe buf.initialize(repeating: nil, count: maxFrames)
        unsafe frameBuffer = buf
        // Warm libunwind / backtrace once outside a signal context.
        _ = unsafe backtrace(buf, 1)

        unsafe previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            let header = "NSException: \(exception.name.rawValue)\nReason: \(exception.reason ?? "none")\n"
            let frames = exception.callStackSymbols.prefix(40).joined(separator: "\n")
            let text = header + frames + "\n"
            try? text.write(to: TraceFile.crashSignalLogURL, atomically: true, encoding: .utf8)
            unsafe CrashTrap.previousExceptionHandler?(exception)
        }

        let signals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE]
        for sig in signals {
            var action = sigaction()
            unsafe action.__sigaction_u.__sa_handler = bumperSignalHandler
            action.sa_flags = SA_RESETHAND | SA_NODEFER
            unsafe sigemptyset(&action.sa_mask)
            unsafe sigaction(sig, &action, nil)
        }
    }

    /// Async-signal-safe writer invoked from `bumperSignalHandler`.
    /// Uses only pre-allocated memory and POSIX `open`/`write`/`fsync`/`close`.
    fileprivate static func writeSignalCrash(_ sig: Int32) {
        let (first, _) = handlingSignal.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing)
        guard first, let cPath = unsafe signalLogPathC else { return }

        let fd = unsafe open(cPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return }

        let label: StaticString = switch sig {
        case SIGABRT: "Signal: SIGABRT (6)\n"
        case SIGSEGV: "Signal: SIGSEGV (11)\n"
        case SIGBUS:  "Signal: SIGBUS (10)\n"
        case SIGILL:  "Signal: SIGILL (4)\n"
        case SIGTRAP: "Signal: SIGTRAP (5)\n"
        case SIGFPE:  "Signal: SIGFPE (8)\n"
        default:      "Signal: unknown\n"
        }
        _ = label.withUTF8Buffer { buf in
            unsafe write(fd, buf.baseAddress, buf.count)
        }
        // Flush the signal header immediately before attempting stack unwinding.
        _ = fsync(fd)

        if let buf = unsafe frameBuffer {
            let count = unsafe backtrace(buf, Int32(maxFrames))
            if count > 0 {
                unsafe backtrace_symbols_fd(buf, count, fd)
                _ = fsync(fd)
            }
        }
        _ = close(fd)
    }
}

private func bumperSignalHandler(_ sig: Int32) {
    CrashTrap.writeSignalCrash(sig)
    // For software signals (SIGABRT/SIGTRAP), re-raise now that SA_RESETHAND
    // has restored SIG_DFL. For hardware faults (SIGSEGV/SIGBUS/SIGILL/SIGFPE),
    // returning re-executes the faulting instruction and preserves its exact PC
    // in Apple's .ips crash log.
    if sig == SIGABRT || sig == SIGTRAP {
        raise(sig)
    }
}

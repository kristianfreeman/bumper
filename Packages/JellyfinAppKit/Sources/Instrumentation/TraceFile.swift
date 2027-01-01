public import Foundation
import Darwin.Mach
import Synchronization

/// Key playback events are appended to Library/Caches/perf/trace.log (fresh
/// each launch, a few KB), with the previous launch rotated to `trace.prev.log`
/// so post-crash diagnostics always include the crashing session's full trace.
/// Always on; `-noTraceFile` turns it off.
public enum TraceFile {
    public static let enabled = !ProcessInfo.processInfo.arguments.contains("-noTraceFile")
    /// `-traceStderr`: also to standard error (a Mac app's sandboxed caches can't be read from a shell).
    static let toStderr = ProcessInfo.processInfo.arguments.contains("-traceStderr")

    public static let directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "perf", directoryHint: .isDirectory)

    public static var currentLogURL: URL { directory.appending(path: "trace.log") }
    public static var previousLogURL: URL { directory.appending(path: "trace.prev.log") }
    public static var crashSignalLogURL: URL { directory.appending(path: "crash-signal.log") }

    /// Seconds per playback-stats line (`-statsWindow <s>`; the matrix uses
    /// short ones to measure a file in seconds, not half a minute).
    public static let statsWindow: Int = max(1, UserDefaults.standard.integer(forKey: "statsWindow").nonZero ?? 10)

    private struct State {
        var handle: FileHandle?
        var rotated = false
    }

    private static let state = Mutex<State>(State())
    private static let start = ContinuousClock.now

    /// Rotates any existing `trace.log` from the previous launch to
    /// `trace.prev.log` before the first write of the current launch.
    public static func rotateIfNeeded(in dir: URL? = nil) {
        if let dir {
            rotateFiles(in: dir)
            return
        }
        state.withLock { s in
            guard !s.rotated else { return }
            s.rotated = true
            rotateFiles(in: directory)
        }
    }

    private static func rotateFiles(in dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let current = dir.appending(path: "trace.log")
        let previous = dir.appending(path: "trace.prev.log")
        try? fm.removeItem(at: previous)
        guard fm.fileExists(atPath: current.path),
              let attrs = try? fm.attributesOfItem(atPath: current.path),
              let size = attrs[.size] as? NSNumber, size.int64Value > 0 else { return }
        try? fm.moveItem(at: current, to: previous)
    }

    public static func write(_ category: String, _ message: String) {
        guard enabled else { return }
        let t = start.duration(to: .now).components
        let line = String(format: "%8.3f [%@] %@\n", Double(t.seconds) + Double(t.attoseconds) / 1e18, category, message)
        if toStderr { FileHandle.standardError.write(Data(line.utf8)) }
        state.withLock { s in
            if !s.rotated {
                s.rotated = true
                rotateFiles(in: directory)
            }
            if s.handle == nil {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = currentLogURL
                FileManager.default.createFile(atPath: url.path, contents: nil)
                s.handle = try? FileHandle(forWritingTo: url)
            }
            try? s.handle?.write(contentsOf: Data(line.utf8))
        }
    }

    /// Current physical memory footprint (`phys_footprint`) in MiB — the exact
    /// counter tvOS/iOS Jetsam uses when deciding to terminate an app for OOM.
    public static func memoryFootprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            unsafe ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                unsafe task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint / (1024 * 1024))
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}

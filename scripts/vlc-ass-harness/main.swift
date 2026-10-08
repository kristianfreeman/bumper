// Minimal VLCKit (macOS) player that logs process memory once a second.
// No Bumper code. Audio is always off (--no-audio). Built and run by
// scripts/vlc-ass-harness.sh; see that script for usage.
import AppKit
import VLCKit
import Darwin

func mallocInUseMB() -> Double {
    var st = malloc_statistics_t()
    malloc_zone_statistics(nil, &st)
    return Double(st.size_in_use) / 1_048_576
}

func memMB() -> (rss: Double, footprint: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return (0, 0) }
    return (Double(info.resident_size) / 1_048_576, Double(info.phys_footprint) / 1_048_576)
}

var args = Array(CommandLine.arguments.dropFirst())
func take(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
// Kept short and small on purpose: runs are capped at 90 s and 1280x720 pt.
let secs = min(90, Double(take("--secs") ?? "60")!)
let start = Double(take("--start") ?? "0")!
let req = (take("--size") ?? "640x360").split(separator: "x").map { CGFloat(Double($0)!) }
let size = [min(req[0], 1280), min(req[1], 720)]
guard let file = args.first else { fputs("usage: harness FILE [--secs N] [--start S] [--size WxH] [vlc options…]\n", stderr); exit(2) }
let vlcOptions = ["--no-audio"] + args.dropFirst()

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Off-screen by default (borderless windows are not constrained to a screen),
// never focused, no Dock icon. HARNESS_ONSCREEN=1 puts a 160x90 window in the
// bottom-left corner instead, for when off-screen windows stop rendering.
let onscreen = ProcessInfo.processInfo.environment["HARNESS_ONSCREEN"] == "1"
let origin = onscreen ? (NSScreen.main?.visibleFrame.origin ?? .zero) : NSPoint(x: -4000, y: -4000)
let frameSize = onscreen ? [CGFloat(160), CGFloat(90)] : size
let window = NSWindow(contentRect: NSRect(x: origin.x, y: origin.y, width: frameSize[0], height: frameSize[1]),
                      styleMask: [.borderless], backing: .buffered, defer: false)
window.setFrameOrigin(origin)
let view = NSView(frame: NSRect(x: 0, y: 0, width: frameSize[0], height: frameSize[1]))
view.wantsLayer = true
window.contentView = view
window.orderBack(nil)   // in the window list (so layers render) but behind everything, off-screen

let library = VLCLibrary(options: vlcOptions)
let player = VLCMediaPlayer(library: library)
player.drawable = view
let media = VLCMedia(path: file)!
if start > 0 { media.addOption(":start-time=\(start)") }
player.media = media
player.audio?.volume = 0
player.play()

let t0 = Date()
var peak = (rss: 0.0, footprint: 0.0)
print("# pid=\(getpid()) file=\(file) size=\(Int(frameSize[0]))x\(Int(frameSize[1])) frame=\(window.frame) screen=\(window.screen?.frame ?? .zero) backingScale=\(window.backingScaleFactor) opts=\(vlcOptions.joined(separator: " "))")
print("wall_s\tmedia_s\trss_mb\tfootprint_mb\tmalloc_in_use_mb")
Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
    let m = memMB()
    peak.rss = max(peak.rss, m.rss); peak.footprint = max(peak.footprint, m.footprint)
    let wall = Date().timeIntervalSince(t0)
    let mt = Double(player.time.intValue) / 1000
    print(String(format: "%.0f\t%.1f\t%.0f\t%.0f\t%.0f", wall, mt, m.rss, m.footprint, mallocInUseMB()))
    fflush(stdout)
    if wall >= secs || (wall > 5 && !player.isPlaying) {
        timer.invalidate()
        print(String(format: "# peak rss=%.0f MB footprint=%.0f MB", peak.rss, peak.footprint))
        player.stop()
        window.close()
        exit(0)
    }
}
app.run()

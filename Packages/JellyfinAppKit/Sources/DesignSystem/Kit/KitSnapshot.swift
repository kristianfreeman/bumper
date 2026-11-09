public import CoreGraphics
public import Foundation
public import SwiftUI
import ImageIO
#if os(macOS)
import AppKit
#endif
import UniformTypeIdentifiers

/// Stories as still pictures: the catalog's preset tiles, and the gallery's
/// images (`-kitSnapshot` on a device or simulator, `KIT_GALLERY` in the
/// Mac's tests). The same renderer everywhere, so what the gallery shows is
/// what the app draws.
@MainActor
public enum KitSnapshot {
    /// One rendered preset, as the gallery's index lists it.
    public struct Entry: Codable, Sendable {
        public var story: String
        public var group: String
        public var name: String
        public var summary: String
        public var preset: String
        public var theme: String
        public var file: String
        public var width: Int
        public var height: Int
        public var knobs: [String: String]
    }

    public struct Index: Codable, Sendable {
        /// "tv", "mac", "pad", "phone".
        public var device: String
        public var os: String
        public var scale: Double
        public var entries: [Entry]
    }

    public static var deviceName: String {
        switch Layout.device { case .tv: "tv"; case .mac: "mac"; case .pad: "pad"; case .phone: "phone" }
    }

    /// The preset on the theme's background, at its natural size.
    public static func image(_ story: KitStory, _ values: KitValues, theme: Theme, scale: CGFloat = 2) -> CGImage? {
        // Stand-in art draws at once: a snapshot can't wait for a decode.
        for hash in KitSamples.hashes { _ = BlurHashCache.shared.decode(hash) }
        let content = KitCanvas(story: story, values: values, theme: theme)
        #if os(macOS)
        // AppKit draws the Mac's borderless buttons (every card): ImageRenderer
        // can't, so the view is drawn as the app shows it, in a window that's
        // never put on screen.
        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        return rep.cgImage
        #else
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return renderer.cgImage
        #endif
    }

    /// Every preset of every story, per theme, as PNGs and `index.json` in `directory`.
    @discardableResult
    public static func export(to directory: URL, themes: [Theme] = [.bumper, .bumperLight], scale: CGFloat = 2) throws -> Index {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var entries: [Entry] = []
        for theme in themes {
            for story in KitStory.all {
                for preset in story.presets {
                    let values = story.values(for: preset)
                    guard let image = image(story, values, theme: theme, scale: scale) else { continue }
                    let file = "\(deviceName)-\(theme.id)-\(story.id)-\(slug(preset.name)).png"
                    try write(image, to: directory.appending(path: file))
                    entries.append(Entry(story: story.id, group: story.group.rawValue, name: story.name, summary: story.summary,
                                         preset: preset.name, theme: theme.name, file: file,
                                         width: Int(CGFloat(image.width) / scale), height: Int(CGFloat(image.height) / scale),
                                         knobs: values.storage))
                }
            }
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let index = Index(device: deviceName, os: "\(osName) \(os.majorVersion).\(os.minorVersion)", scale: scale, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: directory.appending(path: "index-\(deviceName).json"))
        return index
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func slug(_ s: String) -> String {
        s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { out, c in
            if c != "-" || out.last != "-" { out.append(c) }
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static var osName: String {
        #if os(tvOS)
        "tvOS"
        #elseif os(macOS)
        "macOS"
        #else
        Layout.device == .pad ? "iPadOS" : "iOS"
        #endif
    }
}

/// A story drawn on its theme, as the catalog and the gallery show it.
struct KitCanvas: View {
    let story: KitStory
    let values: KitValues
    let theme: Theme

    var body: some View {
        story.view(values)
            .frame(width: story.canvas.map { $0.width > 0 ? $0.width : nil } ?? nil, alignment: .leading)
            .padding(Layout.cardSpacing)
            .background(theme.backgroundGradient)
            .environment(\.theme, theme)
            .environment(\.colorScheme, theme.colorScheme)
    }
}

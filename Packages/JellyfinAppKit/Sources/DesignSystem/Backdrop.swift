import AppCore
import Instrumentation
import os
public import JellyfinAPI
public import SwiftUI

/// A title page's backdrop, and the player's: the picture itself. The
/// current image stays up until the next one is decoded, then the new one
/// fades in *over* it — image to image, never dipping to the plain
/// background in between. (Browsing pages have no backdrop: the theme's.)
public struct FocusBackdrop: View {
    let item: BaseItem?
    @Environment(\.theme) private var theme
    @Environment(\.jellyfin) private var client
    @Environment(\.displayScale) private var scale
    /// A stack of layers, newest on top. Each new image fades in over what's
    /// there on its own animation; the layers it covers are dropped once it's
    /// opaque. Fast focus changes just stack a few fades — no shared opacity
    /// to get stuck half-way, and no dip to the background between images.
    @State private var layers: [Shown] = []
    @State private var sequence = 0

    struct Shown: Identifiable, Equatable {
        let id: Int
        let key: String
        /// nil: no backdrop for this item (the theme background shows).
        let image: CGImage?
        static func == (a: Shown, b: Shown) -> Bool { a.id == b.id }
    }

    public init(_ item: BaseItem?) { self.item = item }

    private var request: ImageRequest? {
        guard let item, let client, let source = ArtworkSource.resolve(item, .backdrop) else { return nil }
        // 1080p: a quarter of the pixels of 4K to fetch, keep and blend, and
        // under the dimming nobody can tell (the A10X can).
        return source.request(client: client, pixelWidth: 1920)
    }


    public var body: some View {
        let request = request
        // First appearance with the image already in memory: draw it in this
        // very frame — no task hop, no fade.
        let immediate: CGImage? = layers.isEmpty ? request.flatMap { ImagePipeline.shared.cachedImage(for: $0) } : nil
        ZStack {
            theme.backgroundGradient
            ZStack {
                if let immediate { layer(immediate) }
                ForEach(layers) { shown in
                    Group {
                        if let image = shown.image { layer(image) } else { theme.backgroundGradient }
                    }
                    .zIndex(Double(shown.id))
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
            // Dim once, above the stack. (An .opacity on the stack applies to
            // each image separately: the outgoing one showed through the
            // incoming one and vanished at the end of the fade — a flicker.)
            // One image, not three full-screen gradient layers: the A10X
            // blends every full-screen layer every frame, and seven of them
            // held Home to ~25 fps while scrolling.
            if let overlay = Self.overlay(for: theme) {
                Image(decorative: overlay, scale: 1).resizable()
            }
        }
        .ignoresSafeArea()
        .task(id: request?.key ?? "none") {
            let key = request?.key ?? "none"
            guard layers.last?.key != key else { return }
            var image: CGImage?
            if let request {
                image = ImagePipeline.shared.cachedImage(for: request)
                if image == nil { image = try? await ImagePipeline.shared.image(for: request) }
                guard image != nil, !Task.isCancelled else { return }        // keep what's shown
            }
            sequence += 1
            let shown = Shown(id: sequence, key: key, image: image)
            if layers.isEmpty, immediate != nil {
                layers = [shown]                                         // already on screen
                return
            }
            // At most two layers (each is a full-screen image to blend): the
            // one fading in and the one under it.
            if layers.count >= 2 {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { layers.removeFirst(layers.count - 1) }
            }
            withAnimation(.easeInOut(duration: 0.35)) { layers.append(shown) }
            // Once it's opaque, drop what it covers. Cancelled (focus moved
            // on): the newer image's task drops everything under it instead.
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            if let i = layers.firstIndex(of: shown), i > 0 {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { layers.removeFirst(i) }
            }
        }
    }

    /// The dim and both gradients as one translucent image, per theme.
    nonisolated(unsafe) private static var overlays: [String: CGImage] = [:]

    static func overlay(for theme: Theme) -> CGImage? {
        if let cached = overlays[theme.id] { return cached }
        let w = 960, h = 540                                   // smooth gradients: scaled up is fine
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let topColor = theme.backgroundTop.cgColorValue, bottomColor = theme.backgroundBottom.cgColorValue
        func alpha(_ c: CGColor, _ a: CGFloat) -> CGColor { c.copy(alpha: a * c.alpha) ?? c }
        func gradient(_ colors: [CGColor], _ locations: [CGFloat], from: CGPoint, to: CGPoint) {
            guard let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
            ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        // CoreGraphics' origin is bottom-left: the screen's top is y = h.
        let top = CGPoint(x: 0, y: h), bottom = CGPoint.zero
        let dim: CGFloat = theme.colorScheme == .light ? 0.65 : 0.45
        gradient([alpha(topColor, dim), alpha(bottomColor, dim)], [0, 1], from: top, to: bottom)
        gradient([alpha(bottomColor, 0.2), alpha(bottomColor, 0.85), bottomColor], [0, 0.5, 1], from: top, to: bottom)
        gradient([alpha(bottomColor, 0.9), alpha(bottomColor, 0)], [0, 1], from: .zero, to: CGPoint(x: w / 2, y: 0))
        let image = ctx.makeImage()
        overlays[theme.id] = image
        return image
    }

    /// Exactly the space offered: an aspect-filled image reports its own
    /// size (1920 wide), which widened every page on a phone. As an overlay
    /// on an empty view it fills the screen and can't push anything.
    private func layer(_ image: CGImage) -> some View {
        Color.clear
            .overlay {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
            .clipped()
    }
}

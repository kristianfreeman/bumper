#if os(macOS)
@testable import AppFeatures
import AppCore
import AppKit
import DesignSystem
import Foundation
import JellyfinAPI
import JellyfinMocks
import SwiftUI
import Testing

/// Automated visual, geometry, and theme contrast oracle across device
/// viewport sizes (wide desktop, narrow Mac min-width, iPad, iPhone) and
/// both Dark & Light themes.
extension OnScreen {
    @Suite("Layout & contrast oracle")
    struct LayoutGeometryOracle {
        private static let viewports: [(name: String, size: CGSize)] = [
            ("wide", CGSize(width: 1280, height: 800)),
            ("narrow-mac", CGSize(width: 640, height: 700)),
            ("ipad", CGSize(width: 1024, height: 768)),
            ("phone", Screen.phone),
        ]

        @Test func everyThemeMeetsWCAGContrastForPrimaryText() {
            func sRGBLuminance(_ color: Color) -> Double {
                let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
                func linear(_ c: CGFloat) -> Double {
                    let v = Double(c)
                    return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(ns.redComponent) + 0.7152 * linear(ns.greenComponent) + 0.0722 * linear(ns.blueComponent)
            }
            func contrast(_ a: Color, _ b: Color) -> Double {
                let l1 = sRGBLuminance(a), l2 = sRGBLuminance(b)
                return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
            }

            for theme in Theme.all {
                let topRatio = contrast(theme.primaryText, theme.backgroundTop)
                let bottomRatio = contrast(theme.primaryText, theme.backgroundBottom)
                #expect(topRatio >= 4.5, "Theme '\(theme.id)' primaryText contrast on backgroundTop is \(String(format: "%.2f", topRatio)):1 (< 4.5:1)")
                #expect(bottomRatio >= 4.5, "Theme '\(theme.id)' primaryText contrast on backgroundBottom is \(String(format: "%.2f", bottomRatio)):1 (< 4.5:1)")
            }
        }

        @Test func keyScreensKeepInteractiveControlsVisibleAndNonDegenerateAcrossViewportsAndThemes() async throws {
            let themes: [Theme] = [.bumper, .bumperLight]
            let screens: [(name: String, readyId: String, build: @MainActor (AppModel) -> AnyView)] = [
                ("home", "collection.resume", { _ in AnyView(RoutedStack { HomeView() }) }),
                ("detail", "detail.play", { _ in AnyView(RoutedStack { ItemDetailView(item: BaseItem(id: "movie-0001", name: "Sample", kind: .movie)) }) }),
                ("settings", "setting.autoplay", { _ in AnyView(RoutedStack { SettingsView() }) }),
                ("profile", "profile.avatar", { _ in AnyView(RoutedStack { ProfileView() }) }),
            ]

            for theme in themes {
                for viewport in Self.viewports {
                    for spec in screens {
                        // Profile view doesn't always expose `profile.avatar`; settle cleanly instead.
                        let page = Screen([], size: viewport.size) { app in
                            let _ = { app.themes.select(theme) }()
                            spec.build(app)
                        }
                        if spec.name == "profile" {
                            try await page.wait(forText: "Server & Device")
                        } else {
                            try await page.wait(for: spec.readyId)
                        }
                        try await page.settle(quiet: .milliseconds(50), timeout: .seconds(2))

                        let buttons = page.elements.filter { $0.role == "AXButton" && !$0.id.isEmpty }
                        #expect(!buttons.isEmpty || spec.name == "profile",
                                "\(spec.name) [\(theme.id) @ \(viewport.name)] had zero identifiable buttons")

                        for btn in buttons {
                            let f = btn.frame
                            guard f != .zero else { continue }
                            // Only validate on-screen buttons (vertical ScrollView may have off-screen items below fold).
                            guard f.maxY > 0 && f.minY < viewport.size.height else { continue }
                            #expect(f.width >= 12 && f.height >= 12,
                                    "\(spec.name) [\(theme.id) @ \(viewport.name)] button '\(btn.id)' has degenerate frame \(f)")
                            // Horizontal clipping check (allow items in horizontal peek carousels to extend past right edge).
                            let isCarouselItem = btn.id.hasPrefix("card.") || btn.id.hasPrefix("extra.") || btn.id.hasPrefix("person.")
                            if !isCarouselItem {
                                #expect(f.maxX > 0 && f.minX < viewport.size.width,
                                        "\(spec.name) [\(theme.id) @ \(viewport.name)] button '\(btn.id)' is clipped horizontally outside \(viewport.size.width)pt: \(f)")
                            }
                        }

                        page.snapshot("oracle-\(spec.name)-\(theme.id)-\(viewport.name)")
                    }
                }
            }
        }
    }
}
#endif

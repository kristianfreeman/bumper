#if os(macOS)
@testable import DesignSystem
import Foundation
import SwiftUI
import Testing

/// The component kit's stories: each preset draws, and (`KIT_GALLERY=<dir>`)
/// the Mac's pictures for the gallery (scripts/kit-gallery.sh).
@MainActor
@Suite("Kit")
struct KitTests {
    @Test func everyPresetDraws() throws {
        let theme = Theme.bumper
        var ids = Set<String>()
        for story in KitStory.all {
            #expect(ids.insert(story.id).inserted, "two stories are \(story.id)")
            for preset in story.presets {
                let image = try #require(KitSnapshot.image(story, story.values(for: preset), theme: theme, scale: 1), "\(story.id) · \(preset.name)")
                #expect(image.width > 20 && image.height > 10, "\(story.id) · \(preset.name) drew \(image.width)×\(image.height)")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KIT_GALLERY"] != nil))
    func exportsTheGallery() throws {
        let dir = URL(filePath: ProcessInfo.processInfo.environment["KIT_GALLERY"]!, directoryHint: .isDirectory)
        let index = try KitSnapshot.export(to: dir)
        #expect(!index.entries.isEmpty)
    }
}
#endif

#if os(macOS)
@testable import AppFeatures

extension OnScreen {
    /// `-kit`: the catalog lists the kit's components by group.
    @Suite("Kit catalog")
    struct KitCatalog {
        @Test func theCatalogOpens() async throws {
            let page = Screen(["-kit"]) { _ in RootView() }
            try await page.wait(forText: "Pick a component")
        }

        /// A component's page: live, its knobs, and its presets.
        @Test func aComponentShowsItsKnobsAndPresets() async throws {
            let pill = try #require(KitStory.all.first { $0.id == "pill" })
            let page = Screen { _ in NavigationStack { KitStoryPage(story: pill, theme: .bumper) } }
            try await page.wait(forText: "Knobs")
            try await page.wait(forText: "Active, detail")
            page.snapshot("kit-pill")
        }
    }
}
#endif

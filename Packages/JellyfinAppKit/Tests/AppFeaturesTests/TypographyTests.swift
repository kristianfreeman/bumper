#if os(macOS)
@testable import AppFeatures
import CoreText
import DesignSystem
import SwiftUI
import Testing

@Suite("Typography")
struct TypographyTests {
    @Test func allTypographyTokensUseSystemFont() {
        let context = EnvironmentValues().fontResolutionContext

        func postScript(_ font: Font) -> String {
            CTFontCopyPostScriptName(font.resolve(in: context).ctFont) as String
        }

        let tokens: [(String, Font)] = [
            ("pageTitle", .pageTitle),
            ("pageTitleSmall", .pageTitleSmall),
            ("sectionTitle", .sectionTitle),
            ("pageLede", .pageLede),
            ("lineTitle", .lineTitle),
            ("lineSubtitle", .lineSubtitle),
            ("sectionSubtitle", .sectionSubtitle),
            ("detailText", .detailText),
            ("smallText", .smallText),
            ("labelText", .labelText),
            ("fineText", .fineText),
            ("cardTitle", .cardTitle),
            ("cardSubtitle", .cardSubtitle),
            ("letterIndex", .letterIndex),
            ("statValue", .statValue),
            ("nowPlayingTitle", .nowPlayingTitle),
            ("nowPlayingByline", .nowPlayingByline),
            ("overlayTitle", .overlayTitle),
            ("playerTitle", .playerTitle),
        ]
        for (name, token) in tokens {
            let ps = postScript(token)
            #expect(!ps.hasPrefix("Geologica"), "\(name) should use the system font, got \(ps)")
        }
    }
}
#endif

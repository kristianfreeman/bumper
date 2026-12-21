#if os(macOS)
@testable import AppFeatures
import AppCore
import CoreText
import DesignSystem
import Foundation
import JellyfinAPI
import SwiftUI
import Testing

@Suite("Typography")
struct TypographyTests {
    @Test func bundledGeologicaDisplayFontsAndLicenseRegisterCleanly() throws {
        #expect(BumperFonts.registerIfNeeded())

        let licenseURL = try #require(BumperFonts.licenseURL)
        let licenseText = try String(contentsOf: licenseURL, encoding: .utf8)
        #expect(licenseText.contains("SIL OPEN FONT LICENSE"))

        #expect(BumperFonts.bundledFaces == ["Geologica-ExtraBold", "Geologica-Black"])
        for face in BumperFonts.bundledFaces {
            let ctFont = CTFontCreateWithName(face as CFString, 24, nil)
            #expect(CTFontCopyPostScriptName(ctFont) as String == face)
        }
    }

    @Test func displayTokensUseGeologicaAndBodyUITokensStaySystem() {
        let context = EnvironmentValues().fontResolutionContext

        func postScript(_ font: Font) -> String {
            CTFontCopyPostScriptName(font.resolve(in: context).ctFont) as String
        }

        // Display titles use bundled Geologica in Black / ExtraBold.
        #expect(postScript(.pageTitle) == "Geologica-Black")
        #expect(postScript(.pageTitleSmall) == "Geologica-Black")
        #expect(postScript(.sectionTitle) == "Geologica-ExtraBold")
        #expect(postScript(.sectionTitle.monospacedDigit()) == "Geologica-ExtraBold")
        #expect(postScript(BumperFonts.display(size: 72, weight: .black)) == "Geologica-Black")
        #expect(postScript(BumperFonts.display(size: 52, weight: .extrabold)) == "Geologica-ExtraBold")

        // Tight negative display tracking is active on the display tokens.
        #expect(BumperFonts.Tracking.pageTitle < 0)
        #expect(BumperFonts.Tracking.pageTitleSmall < 0)
        #expect(BumperFonts.Tracking.sectionTitle < 0)
        #expect(BumperFonts.Tracking.titleArt(fontSize: 72) < 0)

        // Everything else — ledes, list lines, cards, body, labels, metadata,
        // panels, overlays, letter index — remains on the system font.
        let systemTokens: [(String, Font)] = [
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
        for (name, token) in systemTokens {
            let ps = postScript(token)
            #expect(!ps.hasPrefix("Geologica"), "\(name) should stay on system font, got \(ps)")
        }
    }

    @Test func nativeScriptsRenderWithGeologicaAndFallbackScriptsHaveNoMissingGlyphs() {
        let context = EnvironmentValues().fontResolutionContext
        let blackFont = Font.pageTitle.resolve(in: context).ctFont
        let extraBoldFont = Font.sectionTitle.resolve(in: context).ctFont

        let nativeSamples: [(script: String, text: String)] = [
            ("Latin", "Blade Runner 2049 — Continue Watching"),
            ("Vietnamese", "Tiếng Việt · Đường phố Sài Gòn"),
            ("Cyrillic", "Кино и сериалы · Ёжик в тумане"),
            ("Greek", "Ταινίες & Σειρές · Ωμέγα"),
        ]

        let fallbackSamples: [(script: String, text: String)] = [
            ("Japanese", "千と千尋の神隠し"),
            ("Chinese", "卧虎藏龙 · 花样年华"),
            ("Korean", "기생충 · 올드보이"),
            ("Arabic", "السينما العربية"),
            ("Thai", "ภาพยนตร์ไทย"),
            ("Hindi", "सिनेमा और फिल्में"),
        ]

        func inspect(_ text: String, baseFont: CTFont) -> (missing: Int, runFonts: [String]) {
            let attributed = NSAttributedString(string: text, attributes: [.font: baseFont])
            let line = CTLineCreateWithAttributedString(attributed)
            let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
            var missing = 0
            var fonts: [String] = []
            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                if let runFont = attrs[kCTFontAttributeName] {
                    let ps = CTFontCopyPostScriptName(runFont as! CTFont) as String
                    if !fonts.contains(ps) { fonts.append(ps) }
                }
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
                missing += glyphs.filter { $0 == 0 }.count
            }
            return (missing, fonts)
        }

        for baseFont in [blackFont, extraBoldFont] {
            for sample in nativeSamples {
                let result = inspect(sample.text, baseFont: baseFont)
                #expect(result.missing == 0, "Unexpected .notdef glyph in \(sample.script)")
                #expect(result.runFonts.allSatisfy { $0.hasPrefix("Geologica-") },
                        "\(sample.script) should render directly with Geologica, got \(result.runFonts)")
            }
            for sample in fallbackSamples {
                let result = inspect(sample.text, baseFont: baseFont)
                #expect(result.missing == 0, "Missing-glyph box (.notdef) in \(sample.script) fallback")
                #expect(result.runFonts.contains { !$0.hasPrefix("Geologica-") },
                        "\(sample.script) should cascade to a system fallback font, got \(result.runFonts)")
            }
        }
    }
}

extension OnScreen {
    @Suite("Typography Previews")
    struct TypographyPreviews {
        @Test func liveHomeAndDetailInDarkAndLight() async throws {
            for (theme, suffix) in [(Theme.bumper, "dark"), (Theme.bumperLight, "light")] {
                let home = Screen([], size: CGSize(width: 1280, height: 1080)) { app in
                    let _ = { app.themes.select(theme) }()
                    RoutedStack { HomeView() }
                }
                try await home.wait(for: "collection.resume")
                try await home.wait(for: "home.discover")
                home.snapshot("home-\(suffix)")

                let detail = Screen(["-route", "item:movie-0001"], size: CGSize(width: 1280, height: 1080)) { app in
                    let _ = { app.themes.select(theme) }()
                    RoutedStack(initial: app.launchRoute) { Color.clear }
                }
                try await detail.wait(for: "detail.play")
                try await detail.wait(forText: "More Like This")
                detail.snapshot("detail-\(suffix)")
            }
        }

        @Test func beforeAfterComparisonsInDarkAndLight() {
            for (theme, suffix) in [(Theme.bumper, "dark"), (Theme.bumperLight, "light")] {
                let homeCompare = Screen([], size: CGSize(width: 1440, height: 860)) { app in
                    let _ = { app.themes.select(theme) }()
                    BeforeAfterComparison(kind: .home)
                }
                homeCompare.snapshot("compare-home-\(suffix)")

                let detailCompare = Screen([], size: CGSize(width: 1440, height: 920)) { app in
                    let _ = { app.themes.select(theme) }()
                    BeforeAfterComparison(kind: .detail)
                }
                detailCompare.snapshot("compare-detail-\(suffix)")
            }
        }
    }
}

private struct BeforeAfterComparison: View {
    enum Kind { case home, detail }
    let kind: Kind
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.backgroundGradient.ignoresSafeArea()
            VStack(alignment: .leading, spacing: Space.xl) {
                HStack {
                    Text(kind == .home ? "HOME — BEFORE vs AFTER" : "DETAIL PAGE — BEFORE vs AFTER")
                        .font(.labelText.weight(.semibold))
                        .tracking(1.4)
                        .foregroundStyle(theme.secondaryText)
                    Spacer()
                    Text(theme.name)
                        .font(.labelText.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }
                HStack(alignment: .top, spacing: Space.xl) {
                    pane(label: "BEFORE · System SF Pro Bold", useGeologica: false)
                    pane(label: "AFTER · Geologica Black/ExtraBold (Display Only)", useGeologica: true)
                }
            }
            .padding(Space.xxl)
        }
    }

    private func pane(label: String, useGeologica: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(label)
                .font(.labelText.weight(.semibold))
                .foregroundStyle(useGeologica ? theme.accent : theme.secondaryText)
            VStack(alignment: .leading, spacing: Space.xl) {
                if kind == .home {
                    homeMock(useGeologica: useGeologica)
                } else {
                    detailMock(useGeologica: useGeologica)
                }
            }
            .padding(Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.surface.opacity(Dim.secondary), in: .rect(cornerRadius: Radius.large))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func homeMock(useGeologica: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Good evening, Kristian.")
                .font(useGeologica ? .pageTitle : .system(size: Layout.pageTitle, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.pageTitle : 0)
                .foregroundStyle(theme.primaryText)
            Text("Five films arrived this week · System font lede unchanged")
                .font(.pageLede)
                .foregroundStyle(theme.secondaryText)
        }

        VStack(alignment: .leading, spacing: Space.m) {
            Text("Continue Watching")
                .font(useGeologica ? .sectionTitle : .system(size: 21, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.sectionTitle : 0)
                .foregroundStyle(theme.primaryText)
            HStack(spacing: Space.m) {
                posterCard(title: "Blade Runner 2049", sub: "52 min left", colors: [Color(red: 0.14, green: 0.34, blue: 0.42), Color(red: 0.08, green: 0.14, blue: 0.20)])
                posterCard(title: "Arrival", sub: "1h 18m left", colors: [Color(red: 0.28, green: 0.22, blue: 0.36), Color(red: 0.12, green: 0.10, blue: 0.18)])
                posterCard(title: "Dune: Part Two", sub: "2h 04m left", colors: [Color(red: 0.48, green: 0.31, blue: 0.18), Color(red: 0.18, green: 0.11, blue: 0.08)])
            }
        }

        VStack(alignment: .leading, spacing: Space.m) {
            Text("Discover")
                .font(useGeologica ? .sectionTitle : .system(size: 21, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.sectionTitle : 0)
                .foregroundStyle(theme.primaryText)
            discoverLine(title: "Because You Watched Heat", sub: "Crime thrillers and nocturnal neo-noir · 18 films")
            discoverLine(title: "Top Rated Sci-Fi", sub: "Sorted by community rating · 42 films")
        }
    }

    @ViewBuilder
    private func detailMock(useGeologica: Bool) -> some View {
        let heroSize: CGFloat = 45
        VStack(alignment: .leading, spacing: Space.m) {
            Text("SCIENCE FICTION · DENIS VILLENEUVE")
                .font(.labelText.weight(.semibold))
                .foregroundStyle(theme.secondaryText)
            Text("Blade Runner 2049")
                .font(useGeologica ? BumperFonts.display(size: heroSize, weight: .black) : .system(size: heroSize, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.titleArt(fontSize: heroSize) : 0)
                .foregroundStyle(theme.primaryText)
            HStack(spacing: Space.m) {
                Text("2017 · R · 2h 44m · 8.0")
                    .font(.detailText.weight(.medium))
                    .foregroundStyle(theme.secondaryText)
                Badges(["4K", "HDR10", "5.1"])
            }
            Text("Young Blade Runner K's discovery of a long-buried secret leads him to track down former Blade Runner Rick Deckard, who's been missing for thirty years.")
                .font(.detailText)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(3)
            HStack(spacing: Space.m) {
                mockPill("Resume", prominent: true)
                mockPill("Start Over", prominent: false)
                mockPill("Queue", prominent: false)
            }
        }

        VStack(alignment: .leading, spacing: Space.m) {
            Text("Cast & Crew")
                .font(useGeologica ? .sectionTitle : .system(size: 21, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.sectionTitle : 0)
                .foregroundStyle(theme.primaryText)
            HStack(spacing: Space.xl) {
                personChip("Ryan Gosling", role: "Officer K")
                personChip("Harrison Ford", role: "Rick Deckard")
                personChip("Ana de Armas", role: "Joi")
            }
        }

        VStack(alignment: .leading, spacing: Space.s) {
            Text("More Like This · Scripts")
                .font(useGeologica ? .sectionTitle : .system(size: 21, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.sectionTitle : 0)
                .foregroundStyle(theme.primaryText)
            Text("Tiếng Việt · Сталкер · Ταινίες")
                .font(useGeologica ? .pageTitleSmall : .system(size: Layout.pageTitleSmall, weight: .bold))
                .tracking(useGeologica ? BumperFonts.Tracking.pageTitleSmall : 0)
                .foregroundStyle(theme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text("千と千尋の神隠し · 卧虎藏龙 · 기생충 · السينما · ภาพยนตร์ · सिनेमा")
                .font(useGeologica ? .sectionTitle : .system(size: 21, weight: .bold))
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private func posterCard(title: String, sub: String, colors: [Color]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RoundedRectangle(cornerRadius: theme.cardCornerRadius)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 180)
                .overlay(alignment: .bottomLeading) {
                    Capsule().fill(theme.progress).frame(width: 72, height: 4).padding(Space.m)
                }
            Text(title).font(.cardTitle).foregroundStyle(theme.primaryText).lineLimit(1)
            Text(sub).font(.cardSubtitle).foregroundStyle(theme.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func discoverLine(title: String, sub: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title).font(.lineTitle).foregroundStyle(theme.primaryText)
                Text(sub).font(.lineSubtitle).foregroundStyle(theme.secondaryText)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.lineSubtitle.weight(.semibold)).foregroundStyle(theme.secondaryText)
        }
        .padding(.vertical, Space.s)
    }

    private func mockPill(_ title: String, prominent: Bool) -> some View {
        Text(title)
            .font(.detailText.weight(.semibold))
            .foregroundStyle(prominent ? (theme.colorScheme == .light ? .white : .black) : theme.primaryText)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
            .background(prominent ? theme.primaryText : theme.primaryText.opacity(Dim.wash), in: .capsule)
    }

    private func personChip(_ name: String, role: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(name).font(.cardTitle).foregroundStyle(theme.primaryText)
            Text(role).font(.cardSubtitle).foregroundStyle(theme.secondaryText)
        }
    }
}
#endif

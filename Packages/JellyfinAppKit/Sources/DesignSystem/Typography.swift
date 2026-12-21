import CoreText
public import Foundation
public import SwiftUI

/// Bundled Geologica display typography (SIL Open Font License 1.1; see `Fonts/OFL.txt`).
///
/// Geologica is used exclusively for Bumper's high-impact display roles — page
/// titles, section titles, and large detail/masthead titles — in heavy friendly
/// ExtraBold (800) and Black (900) weights with tight tracking, while body,
/// cards, lists, controls, and metadata stay on the system font.
///
/// Geologica covers Latin, Vietnamese, Cyrillic, and Greek natively. Scripts it
/// does not include (Japanese, Chinese, Korean, Arabic, Thai, Hindi, and others)
/// automatically cascade to Apple's system fallback fonts via CoreText with no
/// missing-glyph boxes.
public enum BumperFonts {
    /// Display weights bundled in `Fonts/`.
    public enum DisplayWeight: Sendable {
        /// Geologica ExtraBold (800): section titles and secondary display titles.
        case extrabold
        /// Geologica Black (900): page titles and hero detail/masthead titles.
        case black

        public nonisolated var postScriptName: String {
            switch self {
            case .extrabold: "Geologica-ExtraBold"
            case .black: "Geologica-Black"
            }
        }
    }

    /// Tight negative tracking matching the heavy display treatment
    /// (`-0.03em` for page/detail titles, `-0.025em` for smaller page/masthead
    /// titles, `-0.02em` for section titles).
    public enum Tracking {
        public static let pageTitle: CGFloat = -(Layout.pageTitle * 0.03)
        public static let pageTitleSmall: CGFloat = -(Layout.pageTitleSmall * 0.025)
        public static let sectionTitle: CGFloat = -(Layout.pick(tv: 44, mac: 22, pad: 24, phone: 20) * 0.02)

        public static func titleArt(fontSize: CGFloat) -> CGFloat {
            -(fontSize * 0.03)
        }
    }

    /// PostScript names of every Geologica face bundled in `Fonts/`.
    public nonisolated static let bundledFaces: [String] = [
        DisplayWeight.extrabold.postScriptName,
        DisplayWeight.black.postScriptName,
    ]

    /// Registers the bundled Geologica `.ttf` files in this process once.
    /// Safe to call from any thread or isolation domain; idempotent.
    private nonisolated static let didRegister: Bool = {
        let urls = (Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
            + (Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
        var seen = Set<URL>()
        var registeredAny = false
        var failed = false
        for url in urls where seen.insert(url).inserted {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                registeredAny = true
            } else if let err = error?.takeRetainedValue(),
                      CFErrorGetCode(err) == CTFontManagerError.alreadyRegistered.rawValue {
                registeredAny = true
            } else {
                failed = true
            }
        }
        return registeredAny && !failed
    }()

    /// Ensures the bundled Geologica faces are registered in the current process.
    @discardableResult
    public nonisolated static func registerIfNeeded() -> Bool {
        didRegister
    }

    /// URL of the bundled SIL Open Font License (`OFL.txt`) for Geologica.
    public nonisolated static var licenseURL: URL? {
        Bundle.module.url(forResource: "OFL", withExtension: "txt", subdirectory: "Fonts")
            ?? Bundle.module.url(forResource: "OFL", withExtension: "txt")
    }

    /// Builds a Geologica display `Font`, registering the bundled faces on first use.
    /// Passes `relativeTo:` when supplied so Dynamic Type continues to scale.
    public nonisolated static func display(
        size: CGFloat,
        weight: DisplayWeight,
        relativeTo style: Font.TextStyle? = nil
    ) -> Font {
        _ = registerIfNeeded()
        if let style {
            return .custom(weight.postScriptName, size: size, relativeTo: style)
        }
        return .custom(weight.postScriptName, fixedSize: size)
    }
}

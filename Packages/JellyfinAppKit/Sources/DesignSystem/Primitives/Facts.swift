public import JellyfinAPI
public import SwiftUI

/// The line of facts about a title: "2019 · R · 2h 4m · ★ 7.4 · Crime,
/// Drama". One separator, one order, one way of writing a runtime, wherever
/// a title is described (its page, a card's line, the player).
public struct Facts: View {
    let parts: [String]
    let size: Size
    @Environment(\.theme) private var theme

    public enum Size: Sendable {
        /// Under a title on its page.
        case page
        /// Under a name in a line or a panel.
        case line
    }

    public init(_ parts: [String?], size: Size = .line) {
        self.parts = parts.compactMap { $0 }.filter { !$0.isEmpty }
        self.size = size
    }

    /// A title's facts: year, rating, runtime, score, genres (an episode
    /// leads with "S1 · E4 · Its Name").
    public init(item: BaseItem, size: Size = .page) {
        self.init(Self.parts(for: item), size: size)
    }

    public var body: some View {
        Text(parts.joined(separator: Self.separator))
            .font(size == .page ? .detailText.weight(.medium) : .lineSubtitle)
            .foregroundStyle(theme.secondaryText)
            .lineLimit(Truncation.line)
    }

    /// Between facts.
    public static let separator = " · "

    /// The facts, joined ("" when there are none).
    public static func join(_ parts: [String?]) -> String { line(parts) ?? "" }

    /// The facts, joined, or nil when there are none.
    public static func line(_ parts: [String?]) -> String? {
        let parts = parts.compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: separator)
    }

    public static func parts(for item: BaseItem) -> [String] {
        var parts: [String?] = []
        if item.kind == .episode { parts.append(line([item.episodeLabel, item.name])) }
        parts.append(item.productionYear.map(String.init))
        parts.append(item.officialRating)
        parts.append(item.runtime.map(runtime))
        parts.append(item.communityRating.map { "★ " + $0.formatted(.number.precision(.fractionLength(1))) })
        if let genres = item.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// "2h 4m", "48m".
    public static func runtime(_ d: Duration) -> String {
        let minutes = Int(d.components.seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// How many lines text may take, by what it is. A name never wraps in a
/// line; a card's name may take two; a description shows a few lines.
public enum Truncation {
    /// One line: a line's name, a fact line, a label.
    public static let line = 1
    /// Two: a card's name, a page title, a heading's line under it.
    public static let name = 2
    /// A description on a page.
    public static let prose = Layout.device == .phone ? 3 : 4
}

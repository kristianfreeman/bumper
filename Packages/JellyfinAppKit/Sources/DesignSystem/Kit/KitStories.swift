import JellyfinAPI
import SwiftUI

/// Every story in the kit, in catalog order. A component without one here
/// isn't part of the kit (KitTests checks each public view has one).
extension KitStory {
    public static var all: [KitStory] {
        foundations + controls + cards + feedback + media + collections
    }

    // MARK: Foundations

    static var foundations: [KitStory] { [
        KitStory("foundations.color", group: .foundations, name: "Colour",
                 summary: "The theme's colours. Screens take every colour from the theme: no Color literals.") { _ in
            ThemeSwatches()
        },
        KitStory("foundations.type", group: .foundations, name: "Type",
                 summary: "Text styles by what they're for. Each has its own size per device; screens pick a style, never a point size.",
                 knobs: [.text("sample", "Sample", "Five films arrived this week.")]) { v in
            TypeScale(sample: v.string("sample"))
        },
        KitStory("foundations.spacing", group: .foundations, name: "Spacing & sizes",
                 summary: "Margins, gaps and card widths for this device (Layout).") { _ in
            SpacingScale()
        },
    ] }

    // MARK: Controls

    static var controls: [KitStory] { [
        KitStory("pill", group: .controls, name: "Pill",
                 summary: "The app's one button: a circle with an icon that opens into a capsule with its title when focused (or always, with Title shown).",
                 knobs: [
                    .text("title", "Title", "Play"),
                    .choice("icon", "Icon", ["play.fill", "shuffle", "repeat", "moon.zzz", "list.bullet", "heart", "arrow.down.circle"]),
                    .text("detail", "Detail", ""),
                    .choice("size", "Size", ["small", "regular", "large"], "regular"),
                    .toggle("active", "Active"),
                    .toggle("prominent", "Prominent"),
                    .toggle("alwaysShowsTitle", "Title shown"),
                    .toggle("disabled", "Disabled"),
                    .focused,
                 ],
                 presets: [
                    KitPreset("Rest"),
                    KitPreset("Focused", ["focused": "true"]),
                    KitPreset("Active", ["active": "true", "icon": "shuffle", "title": "Shuffle"]),
                    KitPreset("Active, detail", ["active": "true", "icon": "repeat", "title": "Repeat", "detail": "All", "alwaysShowsTitle": "true"]),
                    KitPreset("Prominent", ["prominent": "true", "alwaysShowsTitle": "true"]),
                    KitPreset("Large", ["size": "large"]),
                    KitPreset("Small", ["size": "small", "icon": "moon.zzz", "title": "Sleep Timer"]),
                    KitPreset("Disabled", ["disabled": "true"]),
                 ]) { v in
            Pill(v.string("title"), systemImage: v.string("icon"), detail: v.optional("detail"), size: PillSize(v.string("size")),
                 active: v.bool("active"), prominent: v.bool("prominent"), alwaysShowsTitle: v.bool("alwaysShowsTitle")) {}
                .disabled(v.bool("disabled"))
        },
    ] }

    // MARK: Cards

    static var cards: [KitStory] { [
        KitStory("card.poster", group: .cards, name: "Poster card",
                 summary: "2:3 — movies, shows, collections. Progress while part-watched; a tick once watched.",
                 knobs: [.text("title", "Title", "The Long Harbour"), .text("detail", "Detail", "2019"),
                         .number("progress", "Progress", 0...1, 0), .toggle("played", "Watched")],
                 presets: [KitPreset("Rest"), KitPreset("In progress", ["progress": "0.4"]), KitPreset("Watched", ["played": "true"]),
                           KitPreset("Long title", ["title": KitSamples.longName])]) { v in
            PosterCard(KitSamples.movie(progress: v.double("progress").nonZero, played: v.bool("played")),
                       title: v.optional("title"), detail: v.optional("detail")) {}
        },
        KitStory("card.landscape", group: .cards, name: "Landscape card",
                 summary: "16:9 — episodes and Continue Watching. A caption in place of the second line; a badge on the art.",
                 knobs: [.text("caption", "Caption", ""), .text("badge", "Badge", ""), .number("progress", "Progress", 0...1, 0)],
                 presets: [KitPreset("Rest"), KitPreset("In progress", ["progress": "0.65"]), KitPreset("Badge", ["badge": "+3 episodes"]),
                           KitPreset("Caption", ["caption": "Monday"])]) { v in
            LandscapeCard(KitSamples.episode(progress: v.double("progress").nonZero), caption: v.optional("caption"), badge: v.optional("badge")) {}
        },
        KitStory("card.square", group: .cards, name: "Square card",
                 summary: "1:1 — albums, artists, audiobooks.",
                 knobs: [.text("name", "Name", "Continuous"), .text("subtitle", "Subtitle", "The Test Pattern"), .number("progress", "Progress", 0...1, 0)],
                 presets: [KitPreset("Album"), KitPreset("Audiobook, in progress", ["name": "The Old Pier", "subtitle": "A. N. Author", "progress": "0.3"]),
                           KitPreset("No subtitle", ["subtitle": ""])]) { v in
            let album = KitSamples.album(name: v.string("name"), artist: v.optional("subtitle"))
            SquareCard(album, subtitle: v.optional("subtitle"), progress: v.double("progress").nonZero) {}
        },
        KitStory("card.person", group: .cards, name: "Person card",
                 summary: "Cast and crew: a circle, their name and role.") { _ in
            PersonCard(KitSamples.person) {}
        },
        KitStory("card.open", group: .cards, name: "Open tile",
                 summary: "The TV's lead rows: focused, it opens to its wide art with the words on it.",
                 knobs: [.choice("shape", "Shape", ["poster", "landscape"]), .focused],
                 presets: [KitPreset("Poster"), KitPreset("Poster, focused", ["focused": "true"]), KitPreset("Landscape", ["shape": "landscape"]),
                           KitPreset("Landscape, focused", ["shape": "landscape", "focused": "true"])]) { v in
            let shape: OpenTile.Shape = v.string("shape") == "landscape" ? .landscape : .poster
            OpenTile(KitSamples.movie, shape: shape, width: shape == .poster ? Layout.posterWidth : Layout.landscapeWidth) {}
        },
        KitStory("card.placeholder", group: .cards, name: "Placeholder card",
                 summary: "A card's place while its page loads: still, so nothing moves when the real cards arrive.") { _ in
            PlaceholderCard(width: Layout.landscapeWidth)
        },
    ] }

    // MARK: Feedback

    static var feedback: [KitStory] { [
        KitStory("progress", group: .feedback, name: "Progress strip",
                 summary: "How far through: on a card's art.",
                 knobs: [.number("value", "Value", 0...1, 0.4)],
                 presets: [KitPreset("Started", ["value": "0.05"]), KitPreset("Halfway", ["value": "0.5"]), KitPreset("Nearly done", ["value": "0.95"])]) { v in
            ProgressStrip(v.double("value")).frame(width: Layout.landscapeWidth)
        },
        KitStory("badge", group: .feedback, name: "Badge",
                 summary: "A short fact in an outline: a rating, 4K, HDR.",
                 knobs: [.text("text", "Text", "PG-13")],
                 presets: [KitPreset("Rating"), KitPreset("Format", ["text": "4K HDR"])]) { v in
            Badge(v.string("text"))
        },
    ] }

    // MARK: Media

    static var media: [KitStory] { [
        KitStory("monogram", group: .media, name: "Monogram",
                 summary: "Someone without a picture: their initials in a circle.",
                 knobs: [.text("name", "Name", "Samantha Reyes"), .number("size", "Size", 24...200, step: 4, 80)]) { v in
            Monogram(v.string("name"), size: v.double("size"))
        },
        KitStory("brand", group: .media, name: "Brand mark",
                 summary: "BUMPER: the wordmark, or the sticker.",
                 knobs: [.choice("kind", "Kind", ["wordmark", "symbol"]), .toggle("still", "Still", true), .number("height", "Height", 16...160, step: 4, 48)],
                 presets: [KitPreset("Wordmark"), KitPreset("Symbol", ["kind": "symbol", "height": "96"])]) { v in
            BrandMark(BrandMark.Kind(rawValue: v.string("kind")) ?? .wordmark, height: v.double("height"), still: v.bool("still"))
        },
    ] }

    // MARK: Collections

    static var collections: [KitStory] { [
        KitStory("shelf", group: .collections, name: "Shelf",
                 summary: "A titled row of cards that scrolls sideways.",
                 knobs: [.text("title", "Title", "Recently added"), .choice("style", "Style", ["poster", "landscape"])],
                 presets: [KitPreset("Posters"), KitPreset("Landscape", ["style": "landscape", "title": "Continue watching"])],
                 canvas: CGSize(width: 1200, height: 0)) { v in
            let landscape = v.string("style") == "landscape"
            Shelf(v.string("title"), items: KitSamples.movies, style: landscape ? .landscape : .poster) { item in
                if landscape { LandscapeCard(item) {} } else { PosterCard(item) {} }
            }
        },
    ] }
}

extension PillSize {
    init(_ name: String) {
        self = switch name {
        case "small": .small
        case "large": .large
        default: .regular
        }
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}

// MARK: - Foundation views

private struct ThemeSwatches: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let swatches: [(String, Color)] = [
            ("backgroundTop", theme.backgroundTop), ("backgroundBottom", theme.backgroundBottom), ("surface", theme.surface),
            ("accent", theme.accent), ("primaryText", theme.primaryText), ("secondaryText", theme.secondaryText), ("progress", theme.progress),
        ]
        VStack(alignment: .leading, spacing: 12) {
            Text(theme.name).font(.sectionTitle).foregroundStyle(theme.primaryText)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.posterWidth), spacing: Layout.cardSpacing)], alignment: .leading, spacing: Layout.cardSpacing) {
                ForEach(swatches, id: \.0) { name, color in
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: theme.cardCornerRadius).fill(color)
                            .frame(height: Layout.posterWidth * 0.6)
                            .overlay(RoundedRectangle(cornerRadius: theme.cardCornerRadius).stroke(theme.primaryText.opacity(0.15)))
                        Text(name).font(.labelText).foregroundStyle(theme.secondaryText)
                    }
                }
            }
            Text("Card corner radius: \(Int(theme.cardCornerRadius)) · focus: \(theme.focusStyle.rawValue)")
                .font(.smallText).foregroundStyle(theme.secondaryText)
        }
    }
}

private struct TypeScale: View {
    let sample: String
    @Environment(\.theme) private var theme

    var body: some View {
        let styles: [(String, Font)] = [
            ("pageTitle", .system(size: Layout.pageTitle, weight: .bold)), ("pageTitleSmall", .system(size: Layout.pageTitleSmall, weight: .bold)),
            ("pageLede", .pageLede), ("sectionTitle", .sectionTitle), ("sectionSubtitle", .sectionSubtitle),
            ("detailText", .detailText), ("smallText", .smallText), ("labelText", .labelText), ("fineText", .fineText),
            ("cardTitle", .cardTitle), ("cardSubtitle", .cardSubtitle),
        ]
        VStack(alignment: .leading, spacing: 14) {
            ForEach(styles, id: \.0) { name, font in
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.fineText).foregroundStyle(theme.secondaryText)
                    Text(sample).font(font).foregroundStyle(theme.primaryText).lineLimit(1)
                }
            }
        }
    }
}

private struct SpacingScale: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let sizes: [(String, CGFloat)] = [
            ("horizontalMargin", Layout.horizontalMargin), ("cardSpacing", Layout.cardSpacing), ("shelfSpacing", Layout.shelfSpacing),
            ("castWidth", Layout.castWidth), ("posterWidth", Layout.posterWidth), ("squareWidth", Layout.squareWidth),
            ("landscapeWidth", Layout.landscapeWidth), ("pill.small", PillSize.small.diameter), ("pill.regular", PillSize.regular.diameter),
            ("pill.large", PillSize.large.diameter),
        ]
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sizes, id: \.0) { name, value in
                HStack(spacing: 12) {
                    Text(name).font(.labelText).foregroundStyle(theme.secondaryText).frame(width: Layout.posterWidth, alignment: .leading)
                    Capsule().fill(theme.accent).frame(width: value, height: 8)
                    Text("\(Int(value))").font(.labelText.monospacedDigit()).foregroundStyle(theme.primaryText)
                }
            }
        }
    }
}

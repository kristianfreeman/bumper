import JellyfinAPI
import SwiftUI

/// Every story in the kit, in catalog order. A component without one here
/// isn't part of the kit (KitTests checks each public view has one).
extension KitStory {
    public static var all: [KitStory] {
        foundations + controls + lists + cards + feedback + media + collections + listeningStories + accountStories + browsingStories + playerStories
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
                 summary: "Space (gaps and padding), Radius (corners) and Size (fixed sizes), for this device. Screens name a step, never a number.") { _ in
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
        KitStory("nowPlaying", group: .controls, name: "Now playing chip",
                 summary: "Back to what's playing while you browse: music, an audiobook.",
                 knobs: [.text("title", "Title", "The Old Pier"), .toggle("playing", "Playing", true), .focused],
                 presets: [KitPreset("Playing"), KitPreset("Paused", ["playing": "false"]), KitPreset("Focused", ["focused": "true"])]) { v in
            NowPlayingChip(v.string("title"), isPlaying: v.bool("playing")) {}
        },
        KitStory("symbolDisc", group: .controls, name: "Symbol disc",
                 summary: "An SF Symbol in a circle: a server, an account action, an empty state.",
                 knobs: [.choice("symbol", "Symbol", ["server.rack", "qrcode", "person.crop.circle", "wifi"]), .focused],
                 presets: [KitPreset("Rest"), KitPreset("Focused", ["focused": "true"])]) { v in
            SymbolDisc(v.string("symbol"))
        },
    ] }

    // MARK: Lists, headers, panels

    static var lists: [KitStory] { [
        KitStory("row", group: .lists, name: "Row",
                 summary: "One line of a list: a number, the speaker, a symbol or a picture; a title and a line under it; something at the end. Songs, chapters, settings, downloads, the player's options.",
                 knobs: [
                    .text("title", "Title", "Still Rising"),
                    .text("subtitle", "Subtitle", "The Test Pattern"),
                    .choice("lead", "Lead", ["number", "playing", "symbol", "artwork", "none"]),
                    .choice("style", "Style", ["plain", "card", "overVideo"]),
                    .text("trailing", "Trailing", "3:42"),
                    .toggle("current", "Current"),
                    .focused,
                 ],
                 presets: [
                    KitPreset("Song"),
                    KitPreset("Playing", ["lead": "playing", "current": "true"]),
                    KitPreset("Focused", ["focused": "true"]),
                    KitPreset("Setting", ["lead": "symbol", "title": "Sleep Timer", "subtitle": "Stops playback after a while.", "trailing": "Off", "style": "card"]),
                    KitPreset("With art", ["lead": "artwork", "title": "The Lighthouse Keeper", "subtitle": "Coastline · S2 E5", "trailing": "47 min"]),
                    KitPreset("Over video", ["style": "overVideo", "lead": "none", "title": "English", "subtitle": "Dolby Digital 5.1", "trailing": "✓"]),
                 ],
                 canvas: CGSize(width: 640, height: 0)) { v in
            let lead: RowLead = switch v.string("lead") {
            case "playing": .playing
            case "symbol": .symbol("moon.zzz")
            case "artwork": .artwork(KitSamples.episode(), .landscape)
            case "none": .none
            default: .number(2)
            }
            let style: KitRow<Text>.Style = switch v.string("style") {
            case "card": .card
            case "overVideo": .overVideo
            default: .plain
            }
            KitRow(v.string("title"), subtitle: v.optional("subtitle"), lead: lead, current: v.bool("current"), style: style) {
                Text(v.string("trailing"))
            }
            .background(style == .overVideo ? VideoInk.backdrop : .clear)
        },
        KitStory("header.page", group: .lists, name: "Page header",
                 summary: "A page's title and the line under it.",
                 knobs: [.text("title", "Title", "Movies"), .text("lede", "Lede", "600 films, 480 you haven't seen."), .choice("size", "Size", ["regular", "small"])],
                 presets: [KitPreset("Regular"), KitPreset("Small", ["size": "small", "title": "Continuous", "lede": "3 songs · 6 min"]), KitPreset("No lede", ["lede": ""])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            PageHeader(v.string("title"), lede: v.optional("lede"), size: v.string("size") == "small" ? .small : .regular)
        },
        KitStory("header.row", group: .lists, name: "Row header",
                 summary: "A row's title on Home and in the libraries, with its line of copy when it has one.",
                 knobs: [.text("title", "Title", "Continue Watching"), .text("subtitle", "Subtitle", "Pick up where you left off.")],
                 presets: [KitPreset("With subtitle"), KitPreset("Title only", ["subtitle": ""])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            RowHeader(v.string("title"), subtitle: v.optional("subtitle"))
        },
        KitStory("panel", group: .lists, name: "Panel",
                 summary: "A panel over the video (glass; a dark fill on older TVs) or on a page, with its title.",
                 knobs: [.text("title", "Title", "Audio"), .choice("style", "Style", ["overVideo", "page"])],
                 presets: [KitPreset("Over video"), KitPreset("On a page", ["style": "page", "title": "Storage"])],
                 canvas: CGSize(width: 640, height: 0)) { v in
            let overVideo = v.string("style") == "overVideo"
            Panel(v.optional("title"), style: overVideo ? .overVideo : .page) {
                KitRow("English", subtitle: "Dolby Digital 5.1", current: true, style: overVideo ? .overVideo : .card)
                KitRow("Japanese", subtitle: "AAC Stereo", style: overVideo ? .overVideo : .card)
            }
            .padding(Space.l)
            .background(overVideo ? KitSamples.videoStill : nil)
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
            ("accent", theme.accent), ("primaryText", theme.primaryText), ("secondaryText", theme.secondaryText), ("tertiaryText", theme.tertiaryText),
            ("fill", theme.fill), ("fillStrong", theme.fillStrong), ("line", theme.line), ("progress", theme.progress), ("warning", theme.warning),
            ("VideoInk.secondary", VideoInk.secondary), ("VideoInk.fill", VideoInk.fill), ("FocusInk.background", FocusInk.background),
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
            ("heroTitle", .heroTitle), ("pageTitle", .pageTitle), ("pageTitleSmall", .pageTitleSmall), ("displayText", .displayText),
            ("pageLede", .pageLede), ("headingText", .headingText), ("rowTitle", .rowTitle), ("bodyText", .bodyText), ("sectionTitle", .sectionTitle), ("sectionSubtitle", .sectionSubtitle),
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
            ("Space.xxs", Space.xxs), ("Space.xs", Space.xs), ("Space.s", Space.s), ("Space.m", Space.m), ("Space.l", Space.l),
            ("Space.xl", Space.xl), ("Space.xxl", Space.xxl), ("Space.xxxl", Space.xxxl),
            ("Radius.xs", Radius.xs), ("Radius.s", Radius.s), ("Radius.m", Radius.m), ("Radius.l", Radius.l), ("Radius.xl", Radius.xl),
            ("Size.hitTarget", Size.hitTarget), ("Size.thumb", Size.thumb), ("Size.lead", Size.lead), ("Size.avatar", Size.avatar),
            ("Size.iconS", Size.iconS), ("Size.iconM", Size.iconM), ("Size.iconL", Size.iconL),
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

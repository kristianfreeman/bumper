public import JellyfinAPI
public import SwiftUI

// The kit's browsing pieces: what Home, the libraries, a title's page, a
// person's page, Search and the app's shell used to draw for themselves
// (the season bar, an iPhone's wide Play, a row's "View all" tile and its
// loading cards, the TV's sidebar title). Each has a story below.

// MARK: - Tokens

extension Space {
    /// Above and below a row of cards that scrolls sideways: room for a
    /// focused card's lift.
    public static let cardLift: CGFloat = 28
    /// Between a browse page's rows (Home, a library), and under its header.
    public static let betweenRows: CGFloat = 80
    /// A browse page's top, above its header (the TV's clears the profile corner).
    public static let pageTop = Layout.pick(tv: 40, mac: 8, pad: 8, phone: 8)
}

extension Size {
    /// How tall a title's page header is at least, its words at the bottom,
    /// over the page's backdrop. An iPhone has the backdrop as a band above
    /// it instead (`BackdropBand`) and no room to spare.
    public static let detailHeader = Layout.pick(tv: 760, mac: 480, pad: 560, phone: 0)
    /// A show's page: the episode's overview keeps this height, so focus
    /// moving along the episodes doesn't shift the buttons under it.
    public static let episodeOverview = Layout.pick(tv: 90, mac: 90, pad: 90, phone: 0)
    /// A person's or an artist's picture at the top of their page (one size for both).
    public static let portrait = Layout.pick(tv: 240, mac: 150, pad: 160, phone: 120)
    /// Home's spotlight: its picture runs up under the page's top, to the edge.
    public static let spotlightBleed = Layout.pick(tv: 110, mac: 18, pad: 18, phone: 18)
    /// Home's spotlight: the top of the page, not all of it (the first row
    /// shows below it, and the next one's title).
    public static func spotlight(_ pageWidth: CGFloat) -> CGFloat {
        switch Layout.device {
        case .tv: 560
        case .phone: 420
        default: max(340, min(pageWidth * 0.4, 520))
        }
    }
    /// A page's loading or empty state (Search finding nothing): this tall,
    /// so it sits in the middle of the room under the TV's keyboard.
    public static let emptyState: CGFloat = 360
    /// The Mac's window: the narrowest it goes, and the width it opens at.
    public static let windowMinWidth: CGFloat = 640
    public static let windowIdealWidth: CGFloat = 1100
}

extension Font {
    /// A title's facts on one line ("2019 · PG-13 · 1h 52m · ★ 7.4").
    public static var metadataText: Font { Layout.device == .phone ? .subheadline : .detailText.weight(.medium) }
    /// A title page's line under its title art: the episode a show's page is on.
    public static var detailHeading: Font { Layout.device == .phone ? .headline : .title3.weight(.semibold) }
}

/// How many lines of running text a page shows before cutting it: more in a
/// hand, where the page scrolls on under it.
public enum TextLines {
    /// A title's overview on its page.
    public static let overview = Layout.device == .phone ? 3 : 4
    /// A person's biography on their page.
    public static let biography = Layout.device == .phone ? 6 : 4
}

extension View {
    /// Shown while what replaces it loads (a new filter's first page):
    /// dimmed, but still there.
    public func dimmedWhile(_ on: Bool) -> some View { opacity(on ? 0.5 : 1) }

    /// Menus as chips (iPhone, iPad, Mac): bordered capsules in `tint`.
    public func chipMenus(tint: Color) -> some View {
        buttonStyle(.bordered).buttonBorderShape(.capsule).tint(tint)
    }
}

// MARK: - Cards

/// A card in a row on Home or in a library. On the TV a focused card opens
/// to its wide art with its words on it (`OpenTile`); on a phone, iPad and
/// Mac it's the poster (`PosterCard`) or the wide card (`LandscapeCard`,
/// which names itself: the show, then the episode) with its name underneath.
public struct BrowseCard: View {
    public enum Shape: Sendable { case poster, landscape }
    /// The TV's first rows lead the page: Continue Watching as big posters
    /// (the open one is the page's hero), Next Up as wide cards. Elsewhere a
    /// lead row is a row like the others.
    public enum Lead: Sendable { case none, posters, wide }

    /// Whether a focused card opens to its wide art (the TV). There the first
    /// row's open card is the page's hero: Home shows no spotlight above it.
    nonisolated public static var opensOnFocus: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }
    /// Continue Watching's cards: the TV's lead posters, wide cards elsewhere.
    nonisolated public static var continueWatchingShape: Shape { opensOnFocus ? .poster : .landscape }

    /// A row's card width: the TV's lead rows' cards are bigger than its
    /// grid's; everywhere else, the grid's.
    nonisolated public static func width(_ lead: Lead, grid: CGFloat) -> CGFloat {
        guard opensOnFocus else { return grid }
        switch lead {
        case .none: return grid
        case .posters: return 340
        case .wide: return 373
        }
    }

    let item: BaseItem
    let shape: Shape
    let lead: Lead
    let width: CGFloat
    let title: String?
    let detail: String?
    let action: () -> Void

    public init(_ item: BaseItem, shape: Shape, lead: Lead = .none, width: CGFloat, title: String? = nil, detail: String? = nil,
                action: @escaping () -> Void) {
        self.item = item
        self.shape = shape
        self.lead = lead
        self.width = width
        self.title = title
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        if Self.opensOnFocus {
            let open: OpenTile.Shape = switch lead {
            case .posters: .poster
            case .wide: .landscape
            case .none: shape == .poster ? .poster : .landscape
            }
            OpenTile(item, shape: open, width: width, title: title, detail: detail, action: action)
        } else if shape == .poster {
            PosterCard(item, width: width, title: title, detail: detail, action: action)
        } else {
            LandscapeCard(item, width: width, action: action)
        }
    }
}

/// A card's place in a row that's still loading: the real cards' shape and
/// size (any aspect), with room for their two lines, so nothing moves when
/// they arrive.
public struct SkeletonCard: View {
    let width: CGFloat
    let aspect: CGFloat
    @Environment(\.theme) private var theme

    public init(width: CGFloat, aspect: CGFloat) {
        self.width = width
        self.aspect = aspect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: theme.cardCornerRadius).fill(theme.surface.opacity(0.5)).frame(width: width, height: width * aspect)
            VStack(alignment: .leading, spacing: 2) {
                Text(" ").font(.labelText)
                Text(" ").font(.fineText)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The last tile of a row with a page behind it: "View all · 124".
public struct ViewAllTile: View {
    let count: Int?
    let width: CGFloat
    let aspect: CGFloat
    let action: () -> Void

    public init(count: Int?, width: CGFloat, aspect: CGFloat, action: @escaping () -> Void) {
        self.count = count
        self.width = width
        self.aspect = aspect
        self.action = action
    }

    public var body: some View {
        Button(action: action) { Face(count: count, width: width, aspect: aspect) }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel("View all")
    }

    private struct Face: View {
        let count: Int?
        let width: CGFloat
        let aspect: CGFloat
        @Environment(\.isFocused) private var systemFocused
        @Environment(\.kitFocused) private var kitFocused
        @Environment(\.theme) private var theme

        var body: some View {
            let focused = systemFocused || kitFocused
            // Sized to the card: the TV's 80 pt circle overflowed a phone's.
            let circle = min(80, max(34, width * aspect * 0.42))
            VStack(spacing: circle * 0.16) {
                Image(systemName: "square.grid.2x2").font(.symbol(circle * 0.42))
                    .frame(width: circle, height: circle)
                    .background(focused ? FocusInk.fill : theme.primaryText.opacity(0.12), in: .circle)
                VStack(spacing: 1) {
                    Text("View all").font((Layout.device == .phone ? Font.caption : .detailText).weight(.semibold))
                    if let count { Text(count.formatted()).font(Layout.device == .phone ? .caption2 : .labelText).opacity(0.7) }
                }
            }
            .foregroundStyle(focused ? FocusInk.foreground : theme.primaryText)
            .frame(width: width, height: width * aspect)
            .background(focused ? FocusInk.background : theme.surface, in: .rect(cornerRadius: 22))
            .scaleEffect(focused ? 1.06 : 1)
            .shadowWhen(focused, color: .black.opacity(0.35), radius: 20, y: 10)
            .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
        }
    }
}

// MARK: - Controls

/// Tabs in a capsule, as the top nav draws its own: the one you're on lit,
/// focus (the TV) white. As wide as they need; more than fit (35 seasons of
/// a long-runner) scroll inside it, the selected one kept in view. A show's
/// seasons.
public struct CapsuleTabs<ID: Hashable>: View {
    public struct Tab: Identifiable {
        public let id: ID
        public let title: String
        /// Its name for tests ("season.2").
        public let identifier: String
        public init(id: ID, title: String, identifier: String) {
            self.id = id
            self.title = title
            self.identifier = identifier
        }
    }

    let tabs: [Tab]
    let selected: ID?
    let pick: (ID) -> Void
    @Environment(\.theme) private var theme

    public init(_ tabs: [Tab], selected: ID?, pick: @escaping (ID) -> Void) {
        self.tabs = tabs
        self.selected = selected
        self.pick = pick
    }

    private static var inset: CGFloat { Layout.pick(tv: 8, mac: 4, pad: 4, phone: 4) }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            row.padding(Self.inset)
                .background(theme.fill, in: .capsule)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    row.padding(Self.inset)
                }
                .scrollIndicators(.hidden)
                .background(theme.fill, in: .capsule)
                .clipShape(.capsule)
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
                .onChange(of: selected) { _, now in
                    guard let now else { return }
                    withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(now, anchor: .center) }
                }
            }
        }
        .padding(.vertical, Layout.pick(tv: 12, mac: 4, pad: 4, phone: 4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvFocusSection()
        .animation(.spring(duration: 0.3, bounce: 0.12), value: selected)
    }

    private var row: some View {
        HStack(spacing: Layout.pick(tv: 6, mac: 2, pad: 2, phone: 2)) {
            ForEach(tabs) { tab in
                Button { pick(tab.id) } label: { TabFace(title: tab.title, selected: selected == tab.id) }
                    .buttonStyle(PillButtonStyle())
                    .id(tab.id)
                    .accessibilityIdentifier(tab.identifier)
                    .accessibilityAddTraits(selected == tab.id ? .isSelected : [])
            }
        }
    }

    private struct TabFace: View {
        let title: String
        let selected: Bool
        @Environment(\.isFocused) private var systemFocused
        @Environment(\.kitFocused) private var kitFocused
        @Environment(\.theme) private var theme

        var body: some View {
            let focused = systemFocused || kitFocused
            Text(title)
                .font((Layout.device == .tv ? Font.callout : .subheadline).weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, Layout.pick(tv: 28, mac: 14, pad: 14, phone: 14))
                .padding(.vertical, Layout.pick(tv: 12, mac: 7, pad: 7, phone: 7))
                .foregroundStyle(focused ? FocusInk.foreground : selected ? theme.primaryText : theme.secondaryText)
                .background {
                    if focused { Capsule().fill(FocusInk.background) } else if selected { Capsule().fill(theme.fillStrong) }
                }
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.spring(duration: 0.25, bounce: 0.15), value: focused)
                .contentShape(.capsule)
        }
    }
}

/// The page's main action as wide as the page, saying what it'll do
/// ("Resume · 42m left"): an iPhone's Play.
public struct WideButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    public init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Layout.pick(tv: 14, mac: 10, pad: 10, phone: 10)) {
                Image(systemName: systemImage)
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.headline)
            .foregroundStyle(theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: Layout.pick(tv: 80, mac: 40, pad: 52, phone: 52))
            .background(theme.accent, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PillButtonStyle())
    }
}

/// A row of pills that scrolls sideways when there are many (a filter's
/// choices: every genre), with room for a focused pill to grow.
public struct PillStrip<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.s) { content }
                .padding(.vertical, Space.s)
                .padding(.horizontal, Layout.pick(tv: 6, mac: 6, pad: 6, phone: 6))
        }
        .tvScrollClipDisabled()
        .scrollIndicators(.hidden)
    }
}

// MARK: - Media

/// A title as its logo where it has one, else in type, sized to the page:
/// never wider than it, so nothing lays out past the screen's edge while
/// the image arrives. `small`: a show's, above the episode it's on.
public struct TitleArt: View {
    let item: BaseItem
    let small: Bool
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    public init(item: BaseItem, small: Bool) {
        self.item = item
        self.small = small
    }

    private var box: CGSize {
        let tv = small ? CGSize(width: 440, height: 130) : CGSize(width: 640, height: 200)
        let scale = Layout.pick(tv: 1, mac: 0.7, pad: 0.75, phone: 0.55)
        let width = min((tv.width * scale).rounded(), (pageWidth * 0.8).rounded())
        return CGSize(width: width, height: (tv.height * scale).rounded())
    }

    private var fontSize: CGFloat {
        let tv: CGFloat = small ? 52 : 72
        return Layout.pick(tv: tv, mac: tv * 0.62, pad: tv * 0.66, phone: small ? 24 : 30)
    }

    public var body: some View {
        if ArtworkSource.resolve(item, .logo) != nil && item.kind != .episode {
            Artwork(item: item, kind: .logo, width: box.width, contentMode: .fit)
                .frame(width: box.width, height: box.height, alignment: .bottomLeading)
        } else {
            Text(item.name ?? "")
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(theme.primaryText)
                .lineLimit(small ? 1 : 2)
                .minimumScaleFactor(0.8)
        }
    }
}

/// An iPhone's backdrop: a band of the art across the top (under the status
/// bar) that fades into the page, instead of the whole screen behind it.
public struct BackdropBand: View {
    let item: BaseItem
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    /// How far the page's title comes up onto the band's fade.
    public static let titleOverlap: CGFloat = 72

    public init(item: BaseItem) { self.item = item }

    public var body: some View {
        let width = pageWidth + 2 * Layout.horizontalMargin
        let height = (width * 0.8).rounded()
        Artwork(item: item, kind: .backdrop, width: width)
            .frame(width: width, height: height)
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: theme.backgroundTop.opacity(0.35), location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: theme.backgroundTop.opacity(0.6), location: 0.62),
                    .init(color: theme.backgroundTop, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Shell

/// You at the top of the TV's sidebar: your picture (else a symbol) and your
/// name, quiet, in the sidebar's title type.
public struct SidebarTitle: View {
    let name: String
    let avatar: Image?

    /// The picture's size (the TV's sidebar draws it at this).
    public static var avatarSize: CGFloat { Layout.pick(tv: 44, mac: 28, pad: 32, phone: 32) }

    public init(_ name: String, avatar: Image?) {
        self.name = name
        self.avatar = avatar
    }

    public var body: some View {
        HStack(spacing: Space.s) {
            if let avatar {
                avatar.renderingMode(.original).resizable().frame(width: Self.avatarSize, height: Self.avatarSize).clipShape(.circle)
            } else {
                Image(systemName: "person.crop.circle").font(.title3)
            }
            Text(name).font(.headline)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Layout.pick(tv: 20, mac: 12, pad: 12, phone: 12))
        .padding(.vertical, Layout.pick(tv: 12, mac: 6, pad: 6, phone: 6))
    }
}

// MARK: - Stories

extension KitStory {
    static var browsingStories: [KitStory] { [
        KitStory("card.browse", group: .cards, name: "Browse card",
                 summary: "A card in a row on Home or in a library: on the TV it opens to its wide art when focused; elsewhere a poster or a wide card with its name underneath. The TV's lead rows draw bigger.",
                 knobs: [.choice("shape", "Shape", ["poster", "landscape"]), .choice("lead", "Lead row", ["none", "posters", "wide"]),
                         .text("title", "Title", ""), .text("detail", "Detail", ""), .focused],
                 presets: [KitPreset("Poster"), KitPreset("Wide", ["shape": "landscape"]),
                           KitPreset("Next Up", ["lead": "wide", "title": "Coastline", "detail": "S2 · E5 · 47m"]),
                           KitPreset("Focused", ["focused": "true"])]) { v in
            let shape: BrowseCard.Shape = v.string("shape") == "landscape" ? .landscape : .poster
            let lead: BrowseCard.Lead = switch v.string("lead") { case "posters": .posters; case "wide": .wide; default: .none }
            let grid = shape == .poster ? Layout.posterWidth : Layout.landscapeWidth
            BrowseCard(KitSamples.movie, shape: shape, lead: lead, width: BrowseCard.width(lead, grid: grid),
                       title: v.optional("title"), detail: v.optional("detail")) {}
        },
        KitStory("card.skeleton", group: .cards, name: "Skeleton card",
                 summary: "A card's place in a row that's still loading, at the real cards' shape and size.",
                 knobs: [.choice("aspect", "Shape", ["landscape", "poster", "square"])],
                 presets: [KitPreset("Landscape"), KitPreset("Poster", ["aspect": "poster"]), KitPreset("Square", ["aspect": "square"])]) { v in
            let aspect: CGFloat = switch v.string("aspect") { case "poster": 1.5; case "square": 1; default: 9.0 / 16.0 }
            SkeletonCard(width: aspect == 1.5 ? Layout.posterWidth : Layout.landscapeWidth, aspect: aspect)
        },
        KitStory("card.viewAll", group: .cards, name: "View all tile",
                 summary: "The last tile of a row with a page behind it, and how many are there.",
                 knobs: [.text("count", "Count", "124"), .choice("aspect", "Shape", ["landscape", "poster"]), .focused],
                 presets: [KitPreset("Rest"), KitPreset("Focused", ["focused": "true"]), KitPreset("Poster", ["aspect": "poster"]),
                           KitPreset("No count", ["count": ""])]) { v in
            let poster = v.string("aspect") == "poster"
            ViewAllTile(count: Int(v.string("count")), width: poster ? Layout.posterWidth : Layout.landscapeWidth, aspect: poster ? 1.5 : 9.0 / 16.0) {}
        },
        KitStory("tabs.capsule", group: .controls, name: "Capsule tabs",
                 summary: "Tabs in a capsule, the one you're on lit: a show's seasons. More than fit scroll inside it.",
                 knobs: [.number("count", "Tabs", 1...30, step: 1, 4), .number("selected", "Selected", 1...30, step: 1, 2), .focused],
                 presets: [KitPreset("Four seasons"), KitPreset("Many", ["count": "24", "selected": "12"]), KitPreset("Focused", ["focused": "true"])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            let tabs = (1...max(1, Int(v.double("count")))).map { CapsuleTabs<Int>.Tab(id: $0, title: "Season \($0)", identifier: "season.\($0)") }
            CapsuleTabs(tabs, selected: Int(v.double("selected"))) { _ in }
        },
        KitStory("button.wide", group: .controls, name: "Wide button",
                 summary: "The page's main action, as wide as the page, saying what it'll do: an iPhone's Play.",
                 knobs: [.text("title", "Title", "Resume · 42m left"), .choice("icon", "Icon", ["play.fill", "play.tv.fill"])],
                 presets: [KitPreset("Resume"), KitPreset("On a TV", ["title": "Play on Living Room", "icon": "play.tv.fill"])],
                 canvas: CGSize(width: 380, height: 0)) { v in
            WideButton(v.string("title"), systemImage: v.string("icon")) {}
        },
        KitStory("pillStrip", group: .controls, name: "Pill strip",
                 summary: "A row of pills that scrolls sideways when there are many: a filter's choices.",
                 knobs: [.number("count", "Pills", 1...20, step: 1, 6)],
                 presets: [KitPreset("A few", ["count": "3"]), KitPreset("Many", ["count": "14"])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            let genres = ["Action", "Comedy", "Drama", "Horror", "Romance", "Sci-Fi", "Thriller", "Western", "Animation", "Documentary",
                          "Family", "Fantasy", "Music", "Mystery", "War", "History", "Crime", "Sport", "Adventure", "Biography"]
            PillStrip {
                ForEach(Array(genres.prefix(max(1, Int(v.double("count"))))).indices, id: \.self) { i in
                    Pill(genres[i], systemImage: i == 1 ? "checkmark" : "circle", size: .small, active: i == 1, alwaysShowsTitle: true) {}
                }
            }
        },
        KitStory("media.titleArt", group: .media, name: "Title art",
                 summary: "A title as its logo, else in type, never wider than the page: the top of a title's page.",
                 knobs: [.toggle("small", "A show's (small)"), .text("name", "Name", "The Long Harbour")],
                 presets: [KitPreset("Film"), KitPreset("Show", ["small": "true", "name": "Coastline"]), KitPreset("Long", ["name": KitSamples.longName])]) { v in
            TitleArt(item: BaseItem(id: "kit-title", name: v.string("name"), kind: .movie), small: v.bool("small"))
        },
        KitStory("media.backdropBand", group: .media, name: "Backdrop band",
                 summary: "An iPhone's backdrop on a title's page: a band of the art across the top, fading into the page.",
                 canvas: CGSize(width: 390, height: 0)) { _ in
            BackdropBand(item: KitSamples.movie).environment(\.pageWidth, 390 - 2 * Layout.horizontalMargin)
        },
        KitStory("sidebar.title", group: .lists, name: "Sidebar title",
                 summary: "You at the top of the TV's sidebar: your picture, else a symbol, and your name.",
                 knobs: [.text("name", "Name", "Samantha")],
                 canvas: CGSize(width: 360, height: 0)) { v in
            SidebarTitle(v.string("name"), avatar: nil)
        },
    ] }
}

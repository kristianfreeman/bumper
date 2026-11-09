public import AppCore
public import SwiftUI

// The kit's pieces for the account side of the app: Settings (the TV's
// tiles, the form's rows, themes), the profile page, signing in, and the
// phone's link to the TV. Each has a story at the bottom of this file.

// MARK: - Behaviour and sizes

extension Platform {
    /// iPhone, iPad and the Mac keep a profile corner in every page's
    /// toolbar (the avatar, Switch User). The TV has none: its Profile is a
    /// tile in Settings, and Switch User is on the Profile page.
    public static let hasProfileCorner = !isTV
}

extension Size {
    /// The signed-in person's picture in a toolbar (the Mac's window, a phone's bar).
    public static let toolbarAvatar = Layout.pick(tv: 48, mac: 26, pad: 32, phone: 32)
    /// The least the first of two blocks side by side (`SideBySide`) may be
    /// squeezed to; nothing on a phone, where they stack.
    public static let sideColumn = Layout.pick(tv: 380, mac: 380, pad: 380, phone: 0)
}

/// The soft surface behind an account's card and the Quick Connect code:
/// the theme's surface, let through a little.
private struct SoftSurface: ViewModifier {
    let padding: CGFloat
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.padding(padding).background(theme.surface.opacity(0.55), in: .rect(cornerRadius: Radius.xl))
    }
}

// MARK: - Settings: the TV's tiles

/// One setting on the TV's Settings page: its symbol, its value (a switch,
/// a choice, a link), its name and what it does. Focused, it turns white
/// and lifts. The face only: put it in a `Button` with `PillButtonStyle`.
///
///     Button { flip() } label: {
///         SettingTile("Skip Intros", detail: "Skips intros and recaps for you.", symbol: "forward", value: .toggle(on))
///     }
///     .buttonStyle(PillButtonStyle())
public struct SettingTile: View {
    public enum Value: Sendable {
        /// A switch, on or off.
        case toggle(Bool)
        /// A choice: the current option's name, and whether its options are showing.
        case choice(String, open: Bool)
        /// Something it does, with what it last said ("Cleared").
        case action(String?)
        /// Somewhere it goes, with a value beside the arrow ("HDR").
        case link(String?)
    }

    let title: String
    let detail: String
    let symbol: String
    let value: Value
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused
    @Environment(\.theme) private var theme

    public init(_ title: String, detail: String, symbol: String, value: Value) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.value = value
    }

    /// The gap between tiles, across and down.
    public static let spacing = Space.l

    /// How many tiles across a page `width` wide.
    public static func columns(for width: CGFloat) -> Int {
        switch Layout.device {
        case .phone: 1
        case .pad: width < 900 ? 2 : 3
        case .tv, .mac: 3
        }
    }

    /// Each tile's width, `columns` of them across `width`.
    public static func width(_ width: CGFloat, columns: Int) -> CGFloat {
        ((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down)
    }

    private var focused: Bool { systemFocused || kitFocused }
    private var ink: Color { focused ? FocusInk.foreground : theme.primaryText }
    private var quiet: Color { focused ? FocusInk.secondary : theme.secondaryText }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .center) {
                SymbolDisc(symbol)
                Spacer(minLength: Space.s)
                valueView
            }
            Text(title).font(.rowTitle).lineLimit(1)
            Text(detail).font(.labelText).foregroundStyle(quiet).lineLimit(2, reservesSpace: true)
        }
        .foregroundStyle(ink)
        .padding(Space.m)
        .background(focused ? FocusInk.background : theme.surface.opacity(0.75), in: .rect(cornerRadius: Radius.l))
        .scaleEffect(focused ? 1.04 : 1)
        .shadowWhen(focused, color: .black.opacity(0.3), radius: 18, y: 10)
        .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
    }

    @ViewBuilder private var valueView: some View {
        switch value {
        case .toggle(let on):
            SwitchMark(on: on, focused: focused)
        case .choice(let current, let open):
            HStack(spacing: Space.xs) {
                Text(current).font(.detailText.weight(.semibold)).lineLimit(1)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.labelText.weight(.bold)).foregroundStyle(quiet)
            }
        case .action(let said):
            if let said { Text(said).font(.detailText.weight(.semibold)) }
        case .link(let said):
            HStack(spacing: Space.xs) {
                if let said { Text(said).font(.detailText.weight(.semibold)).lineLimit(1) }
                Image(systemName: "chevron.right").font(.labelText.weight(.bold)).foregroundStyle(quiet)
            }
        }
    }
}

/// A small switch drawn on a tile: the knob on the right, filled, when on.
private struct SwitchMark: View {
    let on: Bool
    let focused: Bool
    @Environment(\.theme) private var theme

    private static let width = Layout.pick(tv: 64, mac: 36, pad: 44, phone: 44)
    private static var height: CGFloat { width * 0.5625 }
    private static var inset: CGFloat { height / 9 }

    var body: some View {
        Capsule()
            .fill(on ? (focused ? FocusInk.foreground : theme.primaryText) : (focused ? FocusInk.fill : theme.fillStrong))
            .frame(width: Self.width, height: Self.height)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(on ? (focused ? FocusInk.background : theme.backgroundBottom) : (focused ? FocusInk.secondary : theme.secondaryText))
                    .frame(width: Self.height - 2 * Self.inset, height: Self.height - 2 * Self.inset)
                    .padding(Self.inset)
            }
            .animation(.spring(duration: 0.25), value: on)
    }
}

/// Settings tiles in rows. Not lazy: a lazy grid builds tiles only once
/// they're on screen, and Down from the section above found nothing to land on.
public struct SettingTileGrid<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let columns: Int
    let tile: (Item) -> Tile

    public init(_ items: [Item], columns: Int, @ViewBuilder tile: @escaping (Item) -> Tile) {
        self.items = items
        self.columns = max(1, columns)
        self.tile = tile
    }

    public var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: SettingTile.spacing, verticalSpacing: SettingTile.spacing) {
            ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(items[start..<min(start + columns, items.count)]) { tile($0) }
                }
            }
        }
        .tvFocusSection()
    }
}

// MARK: - Settings: the form's rows

/// A setting in the iPhone's, iPad's and Mac's form: its symbol, its name
/// and what it does; a value and an arrow when it goes somewhere. The label
/// of a `Toggle`, a `Picker` or a `Button`.
public struct SettingRow: View {
    let title: String
    let detail: String?
    let symbol: String
    let value: String?
    let chevron: Bool
    let destructive: Bool
    @Environment(\.theme) private var theme

    public init(_ title: String, detail: String? = nil, symbol: String, value: String? = nil, chevron: Bool = false, destructive: Bool = false) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.value = value
        self.chevron = chevron
        self.destructive = destructive
    }

    public var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title).foregroundStyle(destructive ? theme.warning : theme.primaryText)
                    if let detail { Text(detail).font(.smallText).foregroundStyle(theme.secondaryText) }
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(theme.accent)
            }
            if value != nil || chevron {
                Spacer()
                if let value { Text(value).foregroundStyle(theme.secondaryText) }
                if chevron { Image(systemName: "chevron.right").font(.smallText.weight(.semibold)).foregroundStyle(theme.tertiaryText) }
            }
        }
    }
}

/// A theme in the form's list: its accent, its name and tagline, a lock
/// while it's locked, a tick when it's the one in use.
public struct ThemeRow: View {
    let shown: Theme
    let selected: Bool
    let locked: Bool
    @Environment(\.theme) private var theme

    public init(_ theme: Theme, selected: Bool, locked: Bool) {
        self.shown = theme
        self.selected = selected
        self.locked = locked
    }

    public var body: some View {
        HStack(spacing: Space.m) {
            Circle().fill(shown.accent).frame(width: Size.iconM, height: Size.iconM)
                .overlay { Circle().strokeBorder(VideoInk.line, lineWidth: 1) }
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(shown.name).foregroundStyle(theme.primaryText)
                Text(shown.tagline).font(.smallText).foregroundStyle(theme.secondaryText)
            }
            Spacer()
            if locked { Image(systemName: "lock.fill").foregroundStyle(theme.secondaryText) }
            if selected { Image(systemName: "checkmark").foregroundStyle(theme.accent) }
        }
    }
}

// MARK: - Themes

/// A theme to pick: a little picture of it (its background, a few cards in
/// its colours), its name and tagline; a tick when it's in use, a lock while
/// it's locked. Or, with a symbol, a card that leads somewhere ("All Themes").
public struct ThemeCard: View {
    private enum Face {
        case theme(Theme, selected: Bool, locked: Bool)
        case more(symbol: String)
    }

    private let face: Face
    private let title: String
    private let subtitle: String
    private let action: () -> Void
    @Environment(\.theme) private var current

    /// How wide a theme's picture is.
    public static let width = Layout.pick(tv: 240, mac: 160, pad: 180, phone: 150)

    public init(_ theme: Theme, selected: Bool, locked: Bool, action: @escaping () -> Void) {
        face = .theme(theme, selected: selected, locked: locked)
        title = theme.name
        subtitle = theme.tagline
        self.action = action
    }

    public init(_ title: String, subtitle: String, symbol: String, action: @escaping () -> Void) {
        face = .more(symbol: symbol)
        self.title = title
        self.subtitle = subtitle
        self.action = action
    }

    public var body: some View {
        let w = Self.width
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s) {
                switch face {
                case .theme(let theme, let selected, let locked):
                    ThemePicture(theme: theme, width: w)
                        .frame(width: w, height: w * 9 / 16)
                        .clipShape(.rect(cornerRadius: Radius.m))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: locked ? "lock.fill" : selected ? "checkmark.circle.fill" : "")
                                .font(.headingText).padding(Space.s).foregroundStyle(VideoInk.primary)
                        }
                        .cardHighlight()
                case .more(let symbol):
                    Image(systemName: symbol).font(.symbol(Size.iconM, weight: .regular))
                        .frame(width: w, height: w * 9 / 16)
                        .background(current.surface, in: .rect(cornerRadius: Radius.m))
                }
                Text(title).font(.detailText.weight(.semibold)).foregroundStyle(current.primaryText).lineLimit(1)
                Text(subtitle).font(.fineText).foregroundStyle(current.secondaryText).lineLimit(1)
            }
        }
        .buttonStyle(.borderless)
    }
}

/// A theme in miniature: its background with four cards, the first in its accent.
private struct ThemePicture: View {
    let theme: Theme
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            theme.backgroundGradient
            HStack(spacing: width * 0.0375) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: theme.cardCornerRadius / 2)
                        .fill(i == 0 ? theme.accent : theme.surface)
                        .frame(width: width * 0.158, height: width * 0.2375)
                }
            }
            .padding(width / 15)
        }
    }
}

/// An accent colour to pick: a circle of it, ringed when it's the one in use.
public struct AccentSwatch: View {
    let color: Color
    let selected: Bool
    let action: () -> Void

    public init(_ color: Color, selected: Bool, action: @escaping () -> Void) {
        self.color = color
        self.selected = selected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: Size.iconL, height: Size.iconL)
                .overlay(Circle().stroke(VideoInk.primary, lineWidth: selected ? Size.bar / 2 : 0))
        }
        .buttonStyle(.borderless)
    }
}

/// A frame of "video" with a subtitle on it, drawn by the player's own
/// renderer at TV scale: what you pick is what you get.
public struct SubtitlePreview: View {
    let style: SubtitleStyle
    let scale: Double
    let font: SubtitleFont
    let width: CGFloat

    public init(style: SubtitleStyle, scale: Double, font: SubtitleFont = .system, width: CGFloat = 640) {
        self.style = style
        self.scale = scale
        self.font = font
        self.width = width
    }

    /// As wide as fits in a form `available` wide, within reason.
    public static func width(fitting available: CGFloat) -> CGFloat { min(560, max(240, available - 40)) }

    /// A sunset over water, with a bright "sun": the hard case for white words.
    private static let sky = [Color(red: 0.95, green: 0.78, blue: 0.55), Color(red: 0.35, green: 0.55, blue: 0.75), Color(red: 0.1, green: 0.12, blue: 0.2)]

    public var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: Self.sky, startPoint: .topTrailing, endPoint: .bottomLeading)
            Circle().fill(.white.opacity(0.85)).frame(width: width * 0.19).offset(x: width * 0.25, y: -width * 0.31)
            SubtitleText("I never said she stole\nmy money.", style: style, scale: scale, font: font)
                .scaleEffect(width / 1920 * 1.86)      // TV-scale text in a frame a fraction of the TV's width
                .padding(.bottom, width * 0.03)
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(.rect(cornerRadius: Radius.l))
        .animation(.easeOut(duration: 0.15), value: style)
        .animation(.easeOut(duration: 0.15), value: scale)
        .animation(.easeOut(duration: 0.15), value: font)
    }
}

// MARK: - Accounts

/// Who's signed in: their picture, name and server, and what you can do
/// (switch, approve a device, sign out). A card on the TV's Settings page;
/// inline at the top of the form elsewhere.
public struct AccountCard<Avatar: View, Actions: View>: View {
    public enum Style: Sendable {
        /// A card of its own, with its actions as pills (the TV).
        case card
        /// A form's first row: the picture, name and server only.
        case inline
    }

    let name: String
    let lines: [String]
    let style: Style
    let avatar: (CGFloat) -> Avatar
    let actions: Actions
    @Environment(\.theme) private var theme

    /// `avatar` is given the size to draw at.
    public init(_ name: String, lines: [String], style: Style = .card, @ViewBuilder avatar: @escaping (CGFloat) -> Avatar,
                @ViewBuilder actions: () -> Actions) {
        self.name = name
        self.lines = lines
        self.style = style
        self.avatar = avatar
        self.actions = actions()
    }

    public var body: some View {
        switch style {
        case .card:
            HStack(spacing: Space.xl) {
                avatar(Layout.pick(tv: 150, mac: 96, pad: 112, phone: 80))
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(name).font(.system(size: Layout.sectionTitle, weight: .bold)).foregroundStyle(theme.primaryText)
                    ForEach(lines, id: \.self) { Text($0).font(.detailText).foregroundStyle(theme.secondaryText) }
                    HStack(spacing: Space.s) { actions }
                        .padding(.top, Space.s)
                }
                Spacer()
            }
            .modifier(SoftSurface(padding: Space.l))
        case .inline:
            HStack(spacing: Space.l) {
                avatar(Size.avatar)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(name).font(.headingText).foregroundStyle(theme.primaryText)
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line).font(i == 0 ? .subheadline : .smallText).foregroundStyle(theme.secondaryText)
                    }
                }
            }
            .padding(.vertical, Space.xs)
        }
    }
}

extension AccountCard where Actions == EmptyView {
    public init(_ name: String, lines: [String], style: Style = .card, @ViewBuilder avatar: @escaping (CGFloat) -> Avatar) {
        self.init(name, lines: lines, style: style, avatar: avatar) { EmptyView() }
    }
}

/// The top of someone's profile: their picture, name, a role ("Administrator")
/// and a line ("Last active yesterday"), and what you can do there. The
/// TV's is a column beside the numbers; a phone's is centred; an iPad's and
/// the Mac's sit beside the picture.
public struct ProfileHeader<Avatar: View, Actions: View>: View {
    let name: String
    let role: String?
    let line: String?
    let avatar: (CGFloat) -> Avatar
    let actions: Actions
    @Environment(\.theme) private var theme

    /// `avatar` is given the size to draw at.
    public init(_ name: String, role: String? = nil, line: String? = nil, @ViewBuilder avatar: @escaping (CGFloat) -> Avatar,
                @ViewBuilder actions: () -> Actions) {
        self.name = name
        self.role = role
        self.line = line
        self.avatar = avatar
        self.actions = actions()
    }

    public var body: some View {
        switch Layout.device {
        case .tv:
            VStack(spacing: Space.m) {
                avatar(260)
                nameText.font(.system(size: 52, weight: .bold))
                roleTag
                lineText
                actions
                Spacer(minLength: 0)
            }
            .padding(.top, Space.l)
        case .phone:
            VStack(spacing: Space.s) {
                avatar(96)
                VStack(alignment: .center, spacing: Space.xs) {
                    nameText.font(.displayText)
                    HStack(spacing: Space.s) { roleTag; lineText }
                }
                actions
            }
            .frame(maxWidth: .infinity, alignment: .center)
        case .pad, .mac:
            HStack(spacing: Space.l) {
                avatar(112)
                VStack(alignment: .leading, spacing: Space.xs) {
                    nameText.font(.displayText)
                    HStack(spacing: Space.s) { roleTag; lineText }
                    actions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var nameText: some View { Text(name).foregroundStyle(theme.primaryText) }

    @ViewBuilder private var roleTag: some View {
        if let role {
            Text(role).font(.labelText.weight(.semibold))
                .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
                .background(theme.accent.opacity(0.2), in: .capsule)
                .foregroundStyle(theme.accent)
        }
    }

    @ViewBuilder private var lineText: some View {
        if let line { Text(line).font(.detailText).foregroundStyle(theme.secondaryText) }
    }
}

extension ProfileHeader where Actions == EmptyView {
    public init(_ name: String, role: String? = nil, line: String? = nil, @ViewBuilder avatar: @escaping (CGFloat) -> Avatar) {
        self.init(name, role: role, line: line, avatar: avatar) { EmptyView() }
    }
}

/// A profile page: the header, then the rest. The TV puts the header in a
/// column on the left and scrolls the rest beside it; elsewhere it's one
/// scrolling column.
public struct ProfileLayout<Header: View, Content: View>: View {
    let header: Header
    let content: Content

    public init(@ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.header = header()
        self.content = content()
    }

    public var body: some View {
        if Layout.device == .tv {
            HStack(alignment: .top, spacing: Space.xxl) {
                header.frame(width: 520)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) { content }
                        .padding(.vertical, Space.l)
                }
                .tvScrollClipDisabled()
            }
            .padding(.horizontal, Space.l)
            .padding(.top, Space.l)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    header
                    content
                }
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Layout.horizontalMargin)
                .padding(.vertical, Space.l)
            }
            .hidesNavigationBar()
        }
    }
}

/// A block of facts on a page that has nothing else to focus (a profile's
/// numbers): on the surface; on the TV it takes focus with a gentle lift,
/// since tvOS only scrolls to what can be focused.
public struct InfoTile<Content: View>: View {
    let padding: CGFloat
    let content: Content
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    public init(padding: CGFloat = Space.l, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        let padded = content.padding(padding)
        if Layout.device == .tv {
            padded
                .background(theme.surface.opacity(focused ? 1 : 0.7), in: .rect(cornerRadius: Radius.l))
                .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(theme.accent.opacity(focused ? 0.8 : 0), lineWidth: 3))
                .scaleEffect(focused ? 1.03 : 1)
                .shadowWhen(focused, color: .black.opacity(0.35), radius: 18, y: 8)
                .focusable()
                .focused($focused)
                .animation(.easeOut(duration: 0.18), value: focused)
        } else {
            padded.background(theme.surface.opacity(0.7), in: .rect(cornerRadius: Radius.l))
        }
    }
}

/// A number worth knowing ("612 · Movies watched"), with its symbol; "–"
/// until it's known.
public struct StatTile: View {
    let symbol: String
    let value: String?
    let label: String
    @Environment(\.theme) private var theme

    public init(symbol: String, value: String?, label: String) {
        self.symbol = symbol
        self.value = value
        self.label = label
    }

    private var big: Bool { Layout.device == .tv }

    public var body: some View {
        InfoTile(padding: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Image(systemName: symbol).font(big ? .headingText : .bodyText).foregroundStyle(theme.accent)
                Text(value ?? "–").font(.system(size: Layout.pick(tv: 54, mac: 30, pad: 30, phone: 30), weight: .bold).monospacedDigit())
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text(label).font(big ? .detailText : .smallText).foregroundStyle(theme.secondaryText).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.3), value: value)
    }
}

/// Stat tiles in a grid: three across on the TV; as many as fit elsewhere.
public struct StatGrid<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        if Layout.device == .tv {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.l), count: 3), spacing: Space.l) { content }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.pick(tv: 220, mac: 170, pad: 170, phone: 140)), spacing: Space.m)], spacing: Space.m) { content }
        }
    }
}

/// A titled list of names, each with a bar as long as its count is against
/// the most (a profile's favourite genres).
public struct BarList: View {
    public struct Entry: Hashable, Sendable {
        public var name: String
        public var count: Int
        public init(_ name: String, count: Int) {
            self.name = name
            self.count = count
        }
    }

    let title: String
    let entries: [Entry]
    @Environment(\.theme) private var theme

    public init(_ title: String, entries: [Entry]) {
        self.title = title
        self.entries = entries
    }

    private static let nameWidth = Layout.pick(tv: 220, mac: 160, pad: 160, phone: 110)
    private static let countWidth = Layout.pick(tv: 60, mac: 40, pad: 40, phone: 40)
    private static let barHeight = Layout.pick(tv: 14, mac: 10, pad: 10, phone: 10)

    public var body: some View {
        let most = max(1, entries.map(\.count).max() ?? 1)
        VStack(alignment: .leading, spacing: Space.m) {
            Text(title).font(.sectionTitle).foregroundStyle(theme.primaryText)
                .padding(.bottom, Space.xxs)
            ForEach(entries, id: \.self) { e in
                HStack(spacing: Space.m) {
                    Text(e.name).font(.detailText).foregroundStyle(theme.primaryText).lineLimit(1)
                        .frame(width: Self.nameWidth, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(theme.accent.opacity(0.85))
                            .frame(width: max(Self.barHeight, geo.size.width * CGFloat(e.count) / CGFloat(most)))
                    }
                    .frame(height: Self.barHeight)
                    Text("\(e.count)").font(.detailText.monospacedDigit()).foregroundStyle(theme.secondaryText)
                        .frame(width: Self.countWidth, alignment: .trailing)
                }
            }
        }
    }
}

/// A titled list of facts, a name and its value on each line ("Server ·
/// Living Room").
public struct FactList: View {
    public struct Fact: Hashable, Sendable {
        public var label: String
        public var value: String
        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    let title: String
    let facts: [Fact]
    @Environment(\.theme) private var theme

    public init(_ title: String, facts: [Fact]) {
        self.title = title
        self.facts = facts
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(title).font(.sectionTitle).foregroundStyle(theme.primaryText)
            Grid(alignment: .leading, horizontalSpacing: Space.xl, verticalSpacing: Space.s) {
                ForEach(facts, id: \.self) { fact in
                    GridRow {
                        Text(fact.label).foregroundStyle(theme.secondaryText)
                        Text(fact.value).foregroundStyle(theme.primaryText)
                    }
                }
            }
            .font(.detailText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Signing in

/// A small capitalised line over a page's title (the server you're signing in to).
public struct Eyebrow: View {
    let text: String
    @Environment(\.theme) private var theme

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text.uppercased())
            .font(.labelText.weight(.bold)).tracking(Layout.pick(tv: 2, mac: 1, pad: 1, phone: 1))
            .foregroundStyle(theme.secondaryText)
    }
}

/// The name of a group in a short list ("Used before", "On your network").
public struct GroupLabel: View {
    let text: String
    @Environment(\.theme) private var theme

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).font(.rowTitle).foregroundStyle(theme.secondaryText).padding(.top, Space.xs)
    }
}

/// A server to pick (or anything picked from a short list to go on): one
/// wide row, a symbol in a circle, its name and address; focused, it turns
/// white and lifts like a pill opened all the way. A spinner while it's busy.
public struct ServerRow: View {
    let name: String
    let detail: String
    let symbol: String
    let busy: Bool
    let action: () -> Void

    public init(_ name: String, detail: String, symbol: String, busy: Bool = false, action: @escaping () -> Void) {
        self.name = name
        self.detail = detail
        self.symbol = symbol
        self.busy = busy
        self.action = action
    }

    public var body: some View {
        Button(action: action) { ServerRowFace(name: name, detail: detail, symbol: symbol, busy: busy) }
            .buttonStyle(PillButtonStyle())
    }
}

private struct ServerRowFace: View {
    let name: String
    let detail: String
    let symbol: String
    let busy: Bool
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused
    @Environment(\.theme) private var theme

    var body: some View {
        let focused = systemFocused || kitFocused
        HStack(spacing: Space.m) {
            SymbolDisc(symbol)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(name).font(.rowTitle)
                Text(detail).font(.detailText).foregroundStyle(focused ? FocusInk.secondary : theme.secondaryText)
            }
            .lineLimit(1)
            Spacer(minLength: Space.m)
            if busy {
                ProgressView()
            } else {
                Image(systemName: "arrow.right").font(.rowTitle).opacity(focused ? 1 : 0)
            }
        }
        .foregroundStyle(focused ? FocusInk.foreground : theme.primaryText)
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .frame(maxWidth: Size.form)
        .background(focused ? FocusInk.background : theme.fill, in: .rect(cornerRadius: Radius.l))
        .scaleEffect(focused ? 1.04 : 1)
        .shadowWhen(focused, color: .black.opacity(0.35), radius: 20, y: 10)
        .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
    }
}

/// A profile to sign in as ("Who's watching?"): their picture in a circle,
/// their name and a line beneath; focused, the circle lifts and rings.
/// A spinner over it while it signs in.
public struct ProfileTile<Picture: View>: View {
    let name: String
    let caption: String
    let busy: Bool
    let picture: (CGFloat) -> Picture
    let action: () -> Void

    /// `picture` is given the size to draw at.
    public init(_ name: String, caption: String, busy: Bool = false, @ViewBuilder picture: @escaping (CGFloat) -> Picture, action: @escaping () -> Void) {
        self.name = name
        self.caption = caption
        self.busy = busy
        self.picture = picture
        self.action = action
    }

    public var body: some View {
        Button(action: action) { ProfileTileFace(name: name, caption: caption, busy: busy, picture: picture) }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel(name)
    }
}

private struct ProfileTileFace<Picture: View>: View {
    let name: String
    let caption: String
    let busy: Bool
    let picture: (CGFloat) -> Picture
    @Environment(\.isFocused) private var systemFocused
    @Environment(\.kitFocused) private var kitFocused
    @Environment(\.theme) private var theme

    private static var size: CGFloat { Layout.pick(tv: 170, mac: 110, pad: 110, phone: 110) }

    var body: some View {
        let focused = systemFocused || kitFocused
        let size = Self.size
        VStack(spacing: Space.m) {
            ZStack {
                picture(size)
                if busy { Circle().fill(theme.scrim); ProgressView() }
            }
            .frame(width: size, height: size)
            .clipShape(.circle)
            .overlay { Circle().strokeBorder(theme.colorScheme == .light ? theme.primaryText : FocusInk.background, lineWidth: focused ? Layout.pick(tv: 6, mac: 4, pad: 4, phone: 4) : 0) }
            .scaleEffect(focused ? 1.1 : 1)
            .shadowWhen(focused, color: .black.opacity(0.4), radius: 24, y: 12)
            Text(name)
                .font(.rowTitle)
                .foregroundStyle(focused ? theme.primaryText : theme.secondaryText)
                .lineLimit(1)
            Text(caption).font(.fineText).foregroundStyle(theme.tertiaryText)
        }
        .frame(width: size + 40)            // room for a name a little wider than the picture
        .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
    }
}

/// A code to enter on another device (Quick Connect), big, with where to
/// enter it.
public struct CodeCard: View {
    let title: String
    let symbol: String
    let code: String
    let message: String
    let identifier: String?
    @Environment(\.theme) private var theme

    /// `identifier` names the code for tests ("quickconnect.code").
    public init(_ title: String, symbol: String, code: String, message: String, identifier: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.code = code
        self.message = message
        self.identifier = identifier
    }

    private static let digitFont = Layout.pick(tv: 64, mac: 40, pad: 40, phone: 40)
    private static let digitWidth = Layout.pick(tv: 64, mac: 42, pad: 42, phone: 42)
    private static let digitHeight = Layout.pick(tv: 92, mac: 60, pad: 60, phone: 60)
    private static let messageWidth = Layout.pick(tv: 520, mac: 360, pad: 400, phone: 10_000)

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Label(title, systemImage: symbol).font(.rowTitle).foregroundStyle(theme.primaryText)
            HStack(spacing: Space.s) {
                ForEach(Array(code.enumerated()), id: \.offset) { _, c in
                    if c == " " { Color.clear.frame(width: Space.s, height: 1) } else {
                        Text(String(c))
                            .font(.system(size: Self.digitFont, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(theme.primaryText)
                            .frame(width: Self.digitWidth, height: Self.digitHeight)
                            .background(theme.fill, in: .rect(cornerRadius: Radius.m))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(code)
            .accessibilityIdentifier(identifier ?? "")
            Text(message)
                .font(.detailText).foregroundStyle(theme.secondaryText)
                .frame(maxWidth: Self.messageWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(SoftSurface(padding: Space.xl))
    }
}

/// Two blocks side by side (the TV, the Mac, an iPad), or one over the
/// other on a phone, where side by side squeezed the first.
public struct SideBySide<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let layout = Layout.device == .phone
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xxl))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.xxl))
        layout { content }
    }
}

// MARK: - The phone's link to the TV

/// A bar along the foot of the tabs (what's playing on the TV): the main
/// part, something at the end, and how far in as a hairline along its foot.
public struct AccessoryBar<Main: View, Trailing: View>: View {
    let progress: Double?
    let main: Main
    let trailing: Trailing

    /// `progress` 0…1, or nil for no line.
    public init(progress: Double?, @ViewBuilder main: () -> Main, @ViewBuilder trailing: () -> Trailing) {
        self.progress = progress
        self.main = main()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Space.m) {
            main
            trailing
        }
        .padding(.horizontal, Space.m)
        .padding(.bottom, Space.xxs)                // the text sits clear of the progress line
        .frame(maxHeight: .infinity)                // the bar's full height: the line runs along its foot
        .overlay(alignment: .bottom) { line }
    }

    @ViewBuilder private var line: some View {
        if let progress {
            GeometryReader { geo in
                Capsule().fill(.tint)
                    .frame(width: geo.size.width * min(1, max(0, progress)), height: 2)
                    .animation(.linear(duration: 0.5), value: progress)
            }
            .frame(height: 2)
            .padding(.horizontal, Space.xl)
            .padding(.bottom, Space.xxs)
            .allowsHitTesting(false)
        }
    }
}

/// What's playing, for a bar: a still (or a symbol), its title and a line.
public struct MediaLabel: View {
    let title: String
    let detail: String
    let imageURL: URL?
    let symbol: String

    public init(_ title: String, detail: String, imageURL: URL?, symbol: String) {
        self.title = title
        self.detail = detail
        self.imageURL = imageURL
        self.symbol = symbol
    }

    private static let stillWidth = Layout.pick(tv: 96, mac: 48, pad: 48, phone: 48)

    public var body: some View {
        HStack(spacing: Space.m) {
            if let imageURL {
                AsyncImage(url: imageURL) { $0.resizable().aspectRatio(16 / 9, contentMode: .fill) } placeholder: { Color.secondary.opacity(0.2) }
                    .frame(width: Self.stillWidth, height: Self.stillWidth * 9 / 16)
                    .clipShape(.rect(cornerRadius: Radius.xs))
            } else {
                Image(systemName: symbol).font(.body).foregroundStyle(.tint).frame(width: Self.stillWidth)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

/// Play or pause, as a bar's glyph: what a tap will do.
public struct PlayPauseGlyph: View {
    let paused: Bool

    public init(paused: Bool) { self.paused = paused }

    private static let side = Layout.pick(tv: 56, mac: 28, pad: 36, phone: 36)

    public var body: some View {
        Image(systemName: paused ? "play.fill" : "pause.fill").font(.title3)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: Self.side, height: Self.side)
            .contentShape(.rect)
    }
}

/// A short message at the top of the app ("Lost Living Room"), on glass.
public struct NoticeBanner: View {
    let title: String
    let detail: String?
    let symbol: String

    public init(_ title: String, detail: String? = nil, symbol: String) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }

    private static let maxWidth = Layout.pick(tv: 760, mac: 440, pad: 440, phone: 440)

    public var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .frame(maxWidth: Self.maxWidth)
        .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - Stories

extension KitStory {
    static var accountStories: [KitStory] { [
        KitStory("setting.tile", group: .controls, name: "Setting tile",
                 summary: "One setting on the TV's Settings page: a switch, a choice, an action or a link. Focused, it turns white and lifts.",
                 knobs: [
                    .text("title", "Title", "Skip Intros"),
                    .text("detail", "Detail", "Skips intros and recaps for you."),
                    .choice("symbol", "Symbol", ["forward", "speedometer", "trash", "cpu"]),
                    .choice("value", "Value", ["toggle", "choice", "action", "link"]),
                    .toggle("on", "On", true),
                    .toggle("open", "Open"),
                    .text("said", "Value text", "HDR"),
                    .focused,
                 ],
                 presets: [
                    KitPreset("Switch, on"),
                    KitPreset("Switch, off", ["on": "false"]),
                    KitPreset("Focused", ["focused": "true"]),
                    KitPreset("Choice", ["value": "choice", "title": "Maximum Bitrate", "symbol": "speedometer", "detail": "Your server lowers anything above this.", "said": "40 Mbps"]),
                    KitPreset("Choice, open", ["value": "choice", "open": "true", "title": "Maximum Bitrate", "symbol": "speedometer", "said": "40 Mbps"]),
                    KitPreset("Link", ["value": "link", "title": "Device Capabilities", "symbol": "cpu", "detail": "What this Apple TV can play."]),
                    KitPreset("Action", ["value": "action", "title": "Clear Caches", "symbol": "trash", "said": "Cleared"]),
                 ],
                 canvas: CGSize(width: 520, height: 0)) { v in
            let value: SettingTile.Value = switch v.string("value") {
            case "choice": .choice(v.string("said"), open: v.bool("open"))
            case "action": .action(v.optional("said"))
            case "link": .link(v.optional("said"))
            default: .toggle(v.bool("on"))
            }
            SettingTile(v.string("title"), detail: v.string("detail"), symbol: v.string("symbol"), value: value)
                .frame(width: SettingTile.width(Layout.landscapeWidth * 2, columns: 2))
        },
        KitStory("setting.grid", group: .collections, name: "Setting tile grid",
                 summary: "Settings tiles in rows, not lazy, so focus always finds the next row.",
                 knobs: [.number("columns", "Columns", 1...3, step: 1, 3)],
                 canvas: CGSize(width: 1400, height: 0)) { v in
            let columns = Int(v.double("columns"))
            let samples = KitSettingSample.all
            SettingTileGrid(samples, columns: columns) { s in
                SettingTile(s.title, detail: s.detail, symbol: s.symbol, value: s.value)
                    .frame(width: SettingTile.width(Layout.landscapeWidth * 3, columns: columns))
            }
        },
        KitStory("setting.row", group: .lists, name: "Setting row",
                 summary: "A setting in the form (iPhone, iPad, Mac): the label of a switch, a menu or a button; a value and an arrow when it goes somewhere.",
                 knobs: [
                    .text("title", "Title", "Device Capabilities"),
                    .text("detail", "Detail", "What this iPhone can play."),
                    .text("value", "Value", "HDR"),
                    .toggle("chevron", "Arrow", true),
                    .toggle("destructive", "Destructive"),
                 ],
                 presets: [KitPreset("Link"), KitPreset("Label only", ["value": "", "chevron": "false"]),
                           KitPreset("Destructive", ["title": "Remove All Downloads", "detail": "Frees 4.2 GB.", "value": "", "chevron": "false", "destructive": "true"])],
                 canvas: CGSize(width: 480, height: 0)) { v in
            SettingRow(v.string("title"), detail: v.optional("detail"), symbol: "cpu", value: v.optional("value"), chevron: v.bool("chevron"), destructive: v.bool("destructive"))
        },
        KitStory("theme.row", group: .lists, name: "Theme row",
                 summary: "A theme in the form's list: its accent, name and tagline; a lock, a tick.",
                 knobs: [.toggle("selected", "In use"), .toggle("locked", "Locked")],
                 presets: [KitPreset("Rest"), KitPreset("In use", ["selected": "true"]), KitPreset("Locked", ["locked": "true"])],
                 canvas: CGSize(width: 480, height: 0)) { v in
            ThemeRow(Theme.signature[2], selected: v.bool("selected"), locked: v.bool("locked"))
        },
        KitStory("theme.card", group: .cards, name: "Theme card",
                 summary: "A theme to pick, in miniature; or a card that leads to all of them.",
                 knobs: [.choice("kind", "Kind", ["theme", "more"]), .toggle("selected", "In use"), .toggle("locked", "Locked")],
                 presets: [KitPreset("Theme"), KitPreset("In use", ["selected": "true"]), KitPreset("Locked", ["locked": "true"]), KitPreset("All Themes", ["kind": "more"])]) { v in
            if v.string("kind") == "more" {
                ThemeCard("All Themes", subtitle: "\(Theme.all.count) themes and accents", symbol: "square.grid.3x3.fill") {}
            } else {
                ThemeCard(Theme.signature[3], selected: v.bool("selected"), locked: v.bool("locked")) {}
            }
        },
        KitStory("theme.accent", group: .controls, name: "Accent swatch",
                 summary: "An accent colour to pick, ringed when it's in use.",
                 knobs: [.toggle("selected", "In use")],
                 presets: [KitPreset("Rest"), KitPreset("In use", ["selected": "true"])]) { v in
            AccentSwatch(Theme.accentPalette[1], selected: v.bool("selected")) {}
        },
        KitStory("subtitlePreview", group: .media, name: "Subtitle preview",
                 summary: "A frame of video with a subtitle, drawn by the player's renderer: Settings shows what you pick.",
                 knobs: [.choice("style", "Style", SubtitleStyle.allCases.map(\.rawValue)), .number("scale", "Size", 0.6...1.6, step: 0.1, 1)],
                 presets: SubtitleStyle.allCases.map { KitPreset($0.title, ["style": $0.rawValue]) }) { v in
            SubtitlePreview(style: SubtitleStyle(rawValue: v.string("style")) ?? .classic, scale: v.double("scale"), width: Layout.landscapeWidth * 1.4)
        },
        KitStory("account.card", group: .cards, name: "Account card",
                 summary: "Who's signed in: picture, name, server, and what you can do. A card on the TV; a form's first row elsewhere.",
                 knobs: [.choice("style", "Style", ["card", "inline"])],
                 presets: [KitPreset("Card"), KitPreset("Inline", ["style": "inline"])],
                 canvas: CGSize(width: 1200, height: 0)) { v in
            if v.string("style") == "inline" {
                AccountCard("Samantha", lines: ["Living Room", "192.168.1.10 · Jellyfin 10.10.7"], style: .inline) { Monogram("Samantha", size: $0) }
            } else {
                AccountCard("Samantha", lines: ["Living Room · 192.168.1.10 · Jellyfin 10.10.7"]) { Monogram("Samantha", size: $0) } actions: {
                    Pill("Approve a Device", systemImage: "iphone.and.arrow.forward", size: .small, alwaysShowsTitle: true) {}
                    Pill("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", size: .small, alwaysShowsTitle: true) {}
                }
            }
        },
        KitStory("profile.header", group: .media, name: "Profile header",
                 summary: "The top of a profile: picture, name, role and a line. A column on the TV; centred on a phone; beside the picture on iPad and Mac.",
                 knobs: [.text("role", "Role", "Administrator"), .text("line", "Line", "Last active yesterday")],
                 presets: [KitPreset("Administrator"), KitPreset("No role", ["role": ""])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            ProfileHeader("Samantha Reyes", role: v.optional("role"), line: v.optional("line")) { Monogram("Samantha Reyes", size: $0) }
        },
        KitStory("profile.stats", group: .collections, name: "Stat tiles",
                 summary: "Numbers worth knowing, in a grid (three across on the TV); “–” until known. On the TV each takes focus so the page scrolls.",
                 knobs: [.toggle("loading", "Loading")],
                 presets: [KitPreset("Loaded"), KitPreset("Loading", ["loading": "true"])],
                 canvas: CGSize(width: 1100, height: 0)) { v in
            let loading = v.bool("loading")
            StatGrid {
                StatTile(symbol: "film", value: loading ? nil : "612", label: "Movies watched")
                StatTile(symbol: "tv", value: loading ? nil : "1840", label: "Episodes watched")
                StatTile(symbol: "clock", value: loading ? nil : "54 days", label: "Watched")
            }
        },
        KitStory("profile.bars", group: .feedback, name: "Bar list",
                 summary: "Names with bars as long as their counts (favourite genres), in an info tile.",
                 canvas: CGSize(width: 900, height: 0)) { _ in
            InfoTile {
                BarList("Favourite Genres", entries: [.init("Drama", count: 48), .init("Comedy", count: 31), .init("Documentary", count: 12)])
            }
        },
        KitStory("profile.facts", group: .lists, name: "Fact list",
                 summary: "A name and its value on each line (a server, a device), in an info tile.",
                 canvas: CGSize(width: 900, height: 0)) { _ in
            InfoTile {
                FactList("Server & Device", facts: [.init("Server", "Living Room"), .init("Jellyfin", "10.10.7"), .init("App", "Bumper 0.5.0 (1)")])
            }
        },
        KitStory("signin.server", group: .lists, name: "Server row",
                 summary: "A server to pick: a wide row that turns white and lifts when focused; a spinner while it connects.",
                 knobs: [.toggle("busy", "Connecting"), .focused],
                 presets: [KitPreset("Rest"), KitPreset("Focused", ["focused": "true"]), KitPreset("Connecting", ["busy": "true"])],
                 canvas: CGSize(width: 900, height: 0)) { v in
            VStack(alignment: .leading, spacing: Space.s) {
                GroupLabel("On your network")
                ServerRow("Living Room", detail: "http://192.168.1.10:8096", symbol: "server.rack", busy: v.bool("busy")) {}
            }
        },
        KitStory("signin.profile", group: .cards, name: "Profile tile",
                 summary: "A profile to sign in as: picture in a circle that lifts and rings when focused, name and a line beneath.",
                 knobs: [.toggle("busy", "Signing in"), .focused],
                 presets: [KitPreset("Rest"), KitPreset("Focused", ["focused": "true"]), KitPreset("Signing in", ["busy": "true"])]) { v in
            ProfileTile("Samantha", caption: "Password", busy: v.bool("busy"), picture: { Monogram("Samantha", size: $0) }) {}
        },
        KitStory("signin.code", group: .cards, name: "Code card",
                 summary: "A code to enter on another device (Quick Connect), big, with where to enter it.",
                 knobs: [.text("code", "Code", "123 456")],
                 canvas: CGSize(width: 900, height: 0)) { v in
            CodeCard("Quick Connect", symbol: "iphone.radiowaves.left.and.right", code: v.string("code"),
                     message: "In Bumper on another device (Settings → Approve a Device), enter this code.")
        },
        KitStory("signin.header", group: .lists, name: "Eyebrow",
                 summary: "A small capitalised line over a page's title (the server you're signing in to).",
                 canvas: CGSize(width: 900, height: 0)) { _ in
            VStack(alignment: .leading, spacing: Space.s) {
                Eyebrow("Living Room")
                PageHeader("Who's watching?", lede: "Pick your profile. Bumper remembers you after this.")
            }
        },
        KitStory("signin.sideBySide", group: .collections, name: "Side by side",
                 summary: "Two blocks side by side on the TV, Mac and iPad; one over the other on a phone.",
                 canvas: CGSize(width: 1200, height: 0)) { _ in
            SideBySide {
                PageHeader("Who's watching?", lede: "Pick your profile.").frame(minWidth: Size.sideColumn, alignment: .leading)
                CodeCard("Quick Connect", symbol: "iphone.radiowaves.left.and.right", code: "123 456", message: "Enter this code on another device.")
            }
        },
        KitStory("cast.bar", group: .controls, name: "Accessory bar",
                 summary: "Along the foot of a phone's tabs: what's playing on the TV, play/pause, and how far in.",
                 knobs: [.toggle("paused", "Paused"), .number("progress", "Progress", 0...1, 0.3)],
                 presets: [KitPreset("Playing"), KitPreset("Paused", ["paused": "true"])],
                 canvas: CGSize(width: 420, height: 56)) { v in
            AccessoryBar(progress: v.double("progress")) {
                MediaLabel("The Lighthouse Keeper", detail: "Living Room · 12:04 of 42:10", imageURL: nil, symbol: "tv.fill")
            } trailing: {
                PlayPauseGlyph(paused: v.bool("paused"))
            }
        },
        KitStory("cast.notice", group: .feedback, name: "Notice banner",
                 summary: "A short message at the top of the app, on glass.",
                 knobs: [.text("title", "Title", "Lost Living Room"), .text("detail", "Detail", "What you play now plays on this iPhone.")],
                 presets: [KitPreset("With detail"), KitPreset("Title only", ["detail": ""])],
                 canvas: CGSize(width: 480, height: 0)) { v in
            NoticeBanner(v.string("title"), detail: v.optional("detail"), symbol: "tv.slash")
        },
    ] }
}

/// Sample settings for the tile grid's story.
private struct KitSettingSample: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let value: SettingTile.Value

    static let all: [KitSettingSample] = [
        .init(id: "autoplay", title: "Play Next Episode", detail: "Plays the next episode when the credits start.", symbol: "forward.end", value: .toggle(true)),
        .init(id: "intros", title: "Skip Intros", detail: "Skips intros and recaps for you.", symbol: "forward", value: .toggle(false)),
        .init(id: "continue", title: "Keep in Continue Watching", detail: "After that, it leaves the row.", symbol: "clock.arrow.circlepath", value: .choice("A week", open: false)),
        .init(id: "capabilities", title: "Device Capabilities", detail: "What this Apple TV can play.", symbol: "cpu", value: .link("HDR")),
        .init(id: "caches", title: "Clear Caches", detail: "Frees space. Artwork reloads from your server.", symbol: "trash", value: .action(nil)),
    ]
}

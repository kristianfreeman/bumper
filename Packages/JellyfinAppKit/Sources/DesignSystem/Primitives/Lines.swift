public import JellyfinAPI
public import SwiftUI

/// What sits at the start of a list line.
public enum LineLeading {
    case none
    /// An SF Symbol in the accent colour ("Artists", "Settings").
    case symbol(String)
    /// Three small posters, overlapping: what's inside ("Thrillers").
    case posters([BaseItem])
    /// One picture: an album's cover, or a person's or artist's (round).
    case picture(BaseItem, round: Bool)
    /// A track number.
    case number(String)
    /// What's playing now (in place of its number).
    case playing
}

/// One line of a list: something at its start, a name, a line under it,
/// and a chevron when it opens a page. The app's one list row: Discover,
/// music's places and artists, a page's libraries, Settings-like lists.
/// Fixed height, small pictures, no shadow: cheap however many there are.
public struct Line: View {
    let leading: LineLeading
    let title: String
    let subtitle: String?
    let opens: Bool
    let detail: String?
    let marks: [String]
    let emphasised: Bool
    let action: () -> Void

    /// `opens`: a chevron (it opens a page); off for a line that does
    /// something (plays a song). `detail`: a value at its end ("3:41").
    /// `marks`: small symbols before that ("heart.fill"). `emphasised`:
    /// its name in bold (what's playing).
    public init(_ title: String, subtitle: String? = nil, leading: LineLeading = .none, opens: Bool = true,
                detail: String? = nil, marks: [String] = [], emphasised: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading
        self.opens = opens
        self.detail = detail
        self.marks = marks
        self.emphasised = emphasised
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            LineFace(leading: leading, title: title, subtitle: subtitle, opens: opens, detail: detail, marks: marks, emphasised: emphasised)
        }
        .buttonStyle(LineStyle())
    }
}

private struct LineFace: View {
    let leading: LineLeading
    let title: String
    let subtitle: String?
    let opens: Bool
    let detail: String?
    let marks: [String]
    let emphasised: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    private var ink: Color { focused && Platform.isTV ? .black : theme.primaryText }
    private var softInk: Color { focused && Platform.isTV ? .black.opacity(Dim.secondary) : theme.secondaryText }

    var body: some View {
        HStack(spacing: LineMetrics.gap) {
            lead
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(emphasised ? .lineTitle.weight(.bold) : .lineTitle).foregroundStyle(ink).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.lineSubtitle).foregroundStyle(softInk).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(marks, id: \.self) { mark in
                Image(systemName: mark).font(.lineSubtitle).foregroundStyle(focused && Platform.isTV ? Color.black : theme.accent)
            }
            if let detail {
                Text(detail).font(.lineSubtitle.monospacedDigit()).foregroundStyle(softInk)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if opens {
                Image(systemName: "chevron.right").font(.lineSubtitle.weight(.semibold)).foregroundStyle(softInk.opacity(Dim.secondary))
            }
        }
        .frame(minHeight: LineMetrics.height)
        .padding(.horizontal, LineMetrics.inset)
        .contentShape(.rect)
    }

    @ViewBuilder private var lead: some View {
        switch leading {
        case .none:
            EmptyView()
        case .symbol(let name):
            Image(systemName: name).font(.symbol).foregroundStyle(focused && Platform.isTV ? Color.black : theme.accent)
                .frame(width: LineMetrics.symbolWidth)
        case .posters(let items):
            PosterStack(items: items)
        case .picture(let item, let round):
            Artwork(item: item, kind: .poster, width: LineMetrics.picture)
                .frame(width: LineMetrics.picture, height: LineMetrics.picture)
                .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Radius.small)))
        case .number(let n):
            Text(n).font(.lineSubtitle.monospacedDigit()).foregroundStyle(softInk).frame(width: LineMetrics.symbolWidth)
        case .playing:
            Image(systemName: "speaker.wave.2.fill").font(.lineSubtitle).foregroundStyle(focused && Platform.isTV ? Color.black : theme.accent)
                .frame(width: LineMetrics.symbolWidth)
        }
    }
}

/// The TV: a line lifts and turns white when focused, as the system's own
/// lists do. Elsewhere: a hairline under it, and a tint while pressed.
private struct LineStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        if Platform.isTV {
            configuration.label
                .background(RoundedRectangle(cornerRadius: LineMetrics.radius).fill(focused ? Color.white : Color.white.opacity(Dim.wash)))
                .scaleEffect(focused ? 1.03 : 1)
                .animation(Motion.focus, value: focused)
        } else {
            configuration.label
                .background(configuration.isPressed ? theme.primaryText.opacity(Dim.wash) : Color.clear)
                .overlay(alignment: .bottom) { Rectangle().fill(theme.primaryText.opacity(Dim.wash)).frame(height: 0.5).padding(.leading, LineMetrics.inset) }
        }
    }
}

/// Three posters fanned out: a preview of what's behind a line.
public struct PosterStack: View {
    let items: [BaseItem]

    public init(items: [BaseItem]) { self.items = items }

    public var body: some View {
        let w = LineMetrics.poster, h = w * 1.5, step = w * 0.62
        ZStack(alignment: .topLeading) {
            ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { i, item in
                Artwork(item: item, kind: .poster, width: w)
                    .frame(width: w, height: h)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.small))
                    .offset(x: CGFloat(i) * step, y: CGFloat(2 - i) * 2)
            }
            if items.isEmpty {
                ForEach(0..<3, id: \.self) { i in
                    PictureWell(width: w, height: h, radius: Radius.small)
                        .offset(x: CGFloat(i) * step, y: CGFloat(2 - i) * 2)
                }
            }
        }
        .frame(width: w + 2 * step, height: h + 4, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// Lines, one under another; two side by side on a wide page (the TV, a
/// wide Mac window). Short lists render eagerly so tvOS focus never skips
/// off-screen sections inside a `Page`'s outer `ScrollView`; long lists stay
/// lazy so hundreds of tracks or artists build on demand.
public struct LineList<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    let data: Data
    let single: Bool
    let row: (Data.Element) -> Row
    @Environment(\.pageWidth) private var width

    /// Threshold below which rows are materialized eagerly (fixes tvOS focus
    /// skipping/trapping across off-screen `LazyVGrid`/`LazyVStack` sections).
    private static var eagerLimit: Int { 32 }

    /// `single`: always one column (a track list reads down, not across).
    public init(_ data: Data, single: Bool = false, @ViewBuilder row: @escaping (Data.Element) -> Row) {
        self.data = data
        self.single = single
        self.row = row
    }

    public var body: some View {
        let columns = single ? 1 : LineMetrics.columns(in: width)
        if data.count <= Self.eagerLimit {
            eagerBody(columns: columns)
        } else if columns > 1 {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LineMetrics.columnGap, alignment: .top), count: columns),
                      alignment: .leading, spacing: LineMetrics.rowGap) {
                ForEach(data) { item in row(item).id(item.id) }
            }
            .tvFocusSection()
        } else {
            LazyVStack(alignment: .leading, spacing: LineMetrics.rowGap) {
                ForEach(data) { item in row(item).id(item.id) }
            }
        }
    }

    @ViewBuilder
    private func eagerBody(columns: Int) -> some View {
        if columns > 1 {
            let items = Array(data)
            let rowCount = (items.count + columns - 1) / columns
            VStack(alignment: .leading, spacing: LineMetrics.rowGap) {
                ForEach(0..<rowCount, id: \.self) { r in
                    HStack(alignment: .top, spacing: LineMetrics.columnGap) {
                        ForEach(0..<columns, id: \.self) { c in
                            let index = r * columns + c
                            if index < items.count {
                                let item = items[index]
                                row(item)
                                    .id(item.id)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity, maxHeight: 1)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .tvFocusSection()
        } else {
            VStack(alignment: .leading, spacing: LineMetrics.rowGap) {
                ForEach(data) { item in row(item).id(item.id) }
            }
        }
    }
}

/// A list line's sizes, per device.
public enum LineMetrics {
    public static let height = Layout.pick(tv: 96, mac: 52, pad: 56, phone: 54)
    public static let poster = Layout.pick(tv: 46, mac: 28, pad: 30, phone: 30)
    public static let picture = Layout.pick(tv: 72, mac: 40, pad: 44, phone: 44)
    public static let symbolWidth = Layout.pick(tv: 44, mac: 26, pad: 28, phone: 28)
    public static let gap = Layout.pick(tv: 22, mac: 12, pad: 14, phone: 12)
    public static let inset = Layout.pick(tv: 18, mac: 0, pad: 0, phone: 0)
    public static let radius = Layout.pick(tv: 16, mac: 8, pad: 8, phone: 8)
    public static let rowGap = Layout.pick(tv: 12, mac: 0, pad: 0, phone: 0)
    public static let columnGap = Layout.pick(tv: 24, mac: 32, pad: 28, phone: 0)

    /// Two columns once a page is wide enough for two readable lines (an
    /// iPad upright, iPhone Duo open, a Mac window); a phone's one column
    /// is never that wide.
    public static func columns(in width: CGFloat) -> Int {
        width >= Layout.pick(tv: 1200, mac: 760, pad: 640, phone: 640) ? 2 : 1
    }
}

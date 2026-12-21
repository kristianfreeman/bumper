public import AppCore
public import JellyfinAPI
public import SwiftUI

extension EnvironmentValues {
    /// This device's downloads (nil on the TV): cards mark what's downloaded.
    @Entry public var downloadStore: DownloadStore? = nil
}

/// Every card in the app: its picture, and the words under it, lifting as
/// one (`cardLift`). Posters, wide cards, covers, cast, theme previews and
/// See All are all this, so focus looks and moves the same everywhere, in
/// every theme.
public struct CardLockup<Art: View, Words: View>: View {
    public enum Shape: Sendable { case rounded(CGFloat? = nil), circle }

    let width: CGFloat
    let height: CGFloat
    let shape: Shape
    let gap: CGFloat
    let alignment: HorizontalAlignment
    let wordsWidth: CGFloat?
    let art: Art
    let words: Words
    @Environment(\.theme) private var theme

    /// `width` × `height`: the picture. `wordsWidth`: when the words may run
    /// wider than it (a cast member's name under a small circle).
    public init(width: CGFloat, height: CGFloat, shape: Shape = .rounded(), gap: CGFloat = 12, alignment: HorizontalAlignment = .leading,
                wordsWidth: CGFloat? = nil, @ViewBuilder art: () -> Art, @ViewBuilder words: () -> Words) {
        self.width = width
        self.height = height
        self.shape = shape
        self.gap = gap
        self.alignment = alignment
        self.wordsWidth = wordsWidth
        self.art = art()
        self.words = words()
    }

    public var body: some View {
        VStack(alignment: alignment, spacing: gap) {
            picture
            words.frame(width: wordsWidth ?? width, alignment: Alignment(horizontal: alignment, vertical: .top))
        }
        .cardLift(PictureShape(size: CGSize(width: width, height: height), centred: alignment == .center && (wordsWidth ?? width) > width,
                               circle: { if case .circle = shape { true } else { false } }(), radius: radius))
    }

    private var radius: CGFloat {
        if case .rounded(let r) = shape { r ?? theme.cardCornerRadius } else { 0 }
    }

    @ViewBuilder private var picture: some View {
        let framed = art.frame(width: width, height: height)
        if case .circle = shape { framed.clipShape(.circle) } else { framed.clipShape(.rect(cornerRadius: radius)) }
    }
}

/// Where a card's picture is inside the whole card (the picture at the top,
/// the words under it): what the focus sheen and shadow follow.
nonisolated struct PictureShape: Shape {
    let size: CGSize
    /// Centred across a card wider than its picture (cast); else at its left.
    let centred: Bool
    let circle: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let frame = CGRect(x: centred ? (rect.width - size.width) / 2 : 0, y: 0, width: size.width, height: size.height)
        return circle ? Circle().path(in: frame) : RoundedRectangle(cornerRadius: radius).path(in: frame)
    }
}

extension CardLockup where Words == EmptyView {
    /// A card with nothing under it ("See All").
    public init(width: CGFloat, height: CGFloat, shape: Shape = .rounded(), @ViewBuilder art: () -> Art) {
        self.init(width: width, height: height, shape: shape, art: art) { EmptyView() }
    }
}

/// Thin playback-progress bar overlaid on artwork.
public struct ProgressStrip: View {
    let value: Double
    @Environment(\.theme) private var theme

    public init(_ value: Double) { self.value = value }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(Dim.tertiary))
                Capsule().fill(theme.progress).frame(width: max(6, geo.size.width * value))
            }
        }
        .frame(height: 6)
    }
}

/// 2:3 poster card — movies, series, collections.
public struct PosterCard: View {
    let item: BaseItem
    let width: CGFloat
    /// What it says under the poster (the item's name unless given), and a
    /// quieter line under that.
    var title: String? = nil
    var detail: String? = nil
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.playedNow) private var playedNow
    @Environment(\.clearedResume) private var clearedResume

    public init(_ item: BaseItem, width: CGFloat = Layout.posterWidth, title: String? = nil, detail: String? = nil, action: @escaping () -> Void) {
        self.item = item
        self.width = width
        self.title = title
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            CardLockup(width: width, height: width * 1.5, gap: 14) {
                Artwork(item: item, kind: .poster, width: width)
                    .overlay(alignment: .topTrailing) { WatchedBadge(item: item).padding(Space.m) }
                    .overlay(alignment: .topLeading) { DownloadedBadge(item: item).padding(Space.m) }
                    .overlay(alignment: .bottom) {
                        if let p = item.progress, !(playedNow[item.id] ?? item.isPlayed), !clearedResume.contains(item.id) { ProgressStrip(p).padding(Space.m) }
                    }
            } words: {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title ?? item.name ?? "").font(.cardTitle).foregroundStyle(theme.primaryText).lineLimit(1)
                    if let detail {
                        Text(detail).font(.cardSubtitle).foregroundStyle(theme.secondaryText).lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title ?? item.name ?? "Untitled")
    }
}

/// 1:1 card — audiobook covers: title, author, progress.
public struct SquareCard: View {
    let item: BaseItem
    let subtitle: String?
    let progress: Double?
    let width: CGFloat
    let action: () -> Void
    @Environment(\.theme) private var theme

    public init(_ item: BaseItem, subtitle: String?, progress: Double?, width: CGFloat = Layout.squareWidth, action: @escaping () -> Void) {
        self.item = item
        self.subtitle = subtitle
        self.progress = progress
        self.width = width
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            CardLockup(width: width, height: width, gap: 10) {
                Artwork(item: item, kind: .poster, width: width)
                    .overlay(alignment: .bottom) {
                        if let progress { ProgressStrip(progress).padding(Space.m) }
                    }
            } words: {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(item.name ?? "").font(.cardTitle).foregroundStyle(theme.primaryText)
                    Text(subtitle ?? " ").font(.cardSubtitle).foregroundStyle(theme.secondaryText)
                }
                .lineLimit(1)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(item.name ?? "Untitled")
    }
}

/// 16:9 card — continue watching, episodes, next up.
public struct LandscapeCard: View {
    let item: BaseItem
    let width: CGFloat
    let kind: ArtworkKind
    /// In place of the usual second line ("Season 2 · Monday").
    var caption: String? = nil
    /// On the art, bottom left ("+3 episodes").
    var badge: String? = nil
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.playedNow) private var playedNow
    @Environment(\.clearedResume) private var clearedResume

    public init(_ item: BaseItem, width: CGFloat = Layout.landscapeWidth, kind: ArtworkKind = .landscape,
                caption: String? = nil, badge: String? = nil, action: @escaping () -> Void) {
        self.item = item
        self.width = width
        self.kind = kind
        self.caption = caption
        self.badge = badge
        self.action = action
    }

    private var title: String {
        item.kind == .episode ? (item.seriesName ?? item.name ?? "") : (item.name ?? "")
    }

    private var subtitle: String? {
        if let caption { return caption }
        if item.kind == .episode {
            return [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · ")
        }
        return item.productionYear.map(String.init)
    }

    public var body: some View {
        Button(action: action) {
            CardLockup(width: width, height: width * 9 / 16) {
                Artwork(item: item, kind: kind, width: width)
                    .overlay(alignment: .bottom) {
                        if let p = item.progress, !(playedNow[item.id] ?? item.isPlayed), !clearedResume.contains(item.id) {
                            ProgressStrip(p).padding(.horizontal, Space.l).padding(.bottom, Space.m)
                        }
                    }
                    .overlay(alignment: .topTrailing) { WatchedBadge(item: item).padding(Space.m) }
                    .overlay(alignment: .topLeading) { DownloadedBadge(item: item).padding(Space.m) }
                    .overlay(alignment: .bottomLeading) {
                        if let badge {
                            Text(badge).font(.fineText.weight(.semibold)).foregroundStyle(theme.colorScheme == .light ? .white : .black)
                                .padding(.horizontal, Platform.isTV ? 12 : 8).padding(.vertical, Platform.isTV ? 5 : 3)
                                .background(theme.accent, in: .capsule)
                                .padding(Platform.isTV ? 12 : 8)
                        }
                    }
            } words: {
                // Always two lines (an empty one if there's no subtitle): every
                // card is the same height, so grids never re-measure as they scroll.
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title).font(.cardTitle).foregroundStyle(theme.primaryText).lineLimit(1)
                    Text(subtitle ?? " ").font(.cardSubtitle).foregroundStyle(theme.secondaryText).lineLimit(1)
                }
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel([title, subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Round headshot for cast & crew.
public struct PersonCard: View {
    let person: Person
    let action: () -> Void

    public init(_ person: Person, action: @escaping () -> Void) {
        self.person = person
        self.action = action
    }

    @Environment(\.theme) private var theme

    public var body: some View {
        Button(action: action) {
            CardLockup(width: Layout.castWidth, height: Layout.castWidth, shape: .circle, gap: 10, alignment: .center, wordsWidth: Layout.castWidth + 20) {
                Artwork(person.primaryImageTag.map { ArtworkSource(itemId: person.id, type: .primary, tag: $0, blurHash: person.imageBlurHashes?["Primary"]?[$0]) }, kind: .poster, width: Layout.castWidth)
            } words: {
                VStack(spacing: Space.xs) {
                    Text(person.name ?? "").font(Layout.device == .mac ? .subheadline : .caption2).foregroundStyle(theme.primaryText).lineLimit(1)
                    Text(person.role ?? "").font(.cardSubtitle).foregroundStyle(theme.secondaryText).lineLimit(1)
                }
            }
        }
        .buttonStyle(.borderless)
    }
}

/// A film or episode on this device, or a show with episodes on it.
struct DownloadedBadge: View {
    let item: BaseItem
    @Environment(\.downloadStore) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        // Reads the marks only (they change when a download finishes), not progress.
        if let store, item.kind == .series ? store.showsWithDownloads.contains(item.id) : store.downloaded.contains(item.id) {
            Image(systemName: "arrow.down")
                .font(.symbolSmall.bold())
                .foregroundStyle(theme.primaryText)
                .padding(Space.s)
                .background(.black.opacity(Dim.tertiary), in: .circle)
                .accessibilityLabel("Downloaded")
        }
    }
}

struct WatchedBadge: View {
    let item: BaseItem
    @Environment(\.theme) private var theme
    @Environment(\.playedNow) private var playedNow
    @Environment(\.clearedResume) private var clearedResume

    var body: some View {
        if playedNow[item.id] ?? item.isPlayed {
            Image(systemName: "checkmark")
                .font(.symbolSmall.bold())
                .foregroundStyle(.black)
                .padding(Space.s)
                .background(theme.accent, in: .circle)
        } else if let unplayed = item.userData?.unplayedItemCount, unplayed > 0, item.kind == .series || item.kind == .season {
            Text("\(unplayed)")
                .font(.fineText.bold().monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
                .background(theme.accent, in: .capsule)
        }
    }
}

/// "4K", "DOLBY VISION", "ATMOS" style capability badges.
public struct Badge: View {
    let text: String
    @Environment(\.theme) private var theme
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .font(.fineText.weight(.semibold))
            .foregroundStyle(theme.primaryText)
            .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
            .overlay(RoundedRectangle(cornerRadius: Radius.small).stroke(theme.secondaryText.opacity(Dim.secondary), lineWidth: 1.5))
    }
}

/// A card's place while its page loads: the card's shape and its two lines,
/// still (motion while waiting reads as flicker), so nothing moves when the
/// real cards arrive.
public struct PlaceholderCard: View {
    let width: CGFloat
    let aspect: CGFloat
    @Environment(\.theme) private var theme

    public init(width: CGFloat, aspect: CGFloat = 9.0 / 16.0) { self.width = width; self.aspect = aspect }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            RoundedRectangle(cornerRadius: theme.cardCornerRadius)
                .fill(theme.placeholder)
                .frame(width: width, height: width * aspect)
            Capsule().fill(theme.placeholder).frame(width: width * 0.6, height: Space.m)
            Capsule().fill(theme.placeholder).frame(width: width * 0.35, height: Space.s)
        }
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// Watched or not, as just set in the app, by item id: cards show it at
    /// once, before the server answers or the page reloads.
    @Entry public var playedNow: [String: Bool] = [:]
    /// Items whose resume position was just cleared ("Start Over Next Time" or
    /// marked watched): cards drop their progress strip at once.
    @Entry public var clearedResume: Set<String> = []
}

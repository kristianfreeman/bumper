public import JellyfinAPI
public import SwiftUI

/// Every browsing page: a title (and a line under it), then sections, in
/// one vertical scroll over the theme's background. Nothing behind it moves
/// with focus, and nothing on it draws a shadow or a blur.
///
/// A page's sections are `PageSection`s holding the other primitives:
/// `LineList`, `CardGrid` and `CardRow`.
public struct Page<Accessory: View, Content: View>: View {
    let title: String?
    let lede: String?
    let small: Bool
    let identifier: String?
    let keepsBar: Bool
    let backdrop: BaseItem?
    let accessory: Accessory
    let content: Content
    @Environment(\.theme) private var theme

    /// `small`: a page about one thing (a genre, an album), its name a size
    /// down. `keepsBar`: the navigation bar stays (Search's field is in it).
    /// `backdrop`: a title's page, over its art (still: it never follows
    /// focus) — on an iPhone the `TitleMasthead` draws it as a band instead.
    public init(_ title: String?, lede: String? = nil, small: Bool = false, identifier: String? = nil, keepsBar: Bool = false,
                backdrop: BaseItem? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.backdrop = backdrop
        self.lede = lede
        self.small = small
        self.identifier = identifier
        self.keepsBar = keepsBar
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: PageMetrics.sectionGap) {
                if title != nil || lede != nil {
                    VStack(alignment: .leading, spacing: PageMetrics.ledeGap) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xl) {
                            if let title {
                                Text(title).font(small ? .pageTitleSmall : .pageTitle)
                                    .tracking(small ? BumperFonts.Tracking.pageTitleSmall : BumperFonts.Tracking.pageTitle)
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(2)
                                    .accessibilityIdentifier(identifier ?? "")
                            }
                            Spacer(minLength: 0)
                            accessory
                        }
                        if let lede {
                            Text(lede).font(.pageLede).foregroundStyle(theme.secondaryText).lineLimit(3)
                        }
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.top, underBand ? 0 : PageMetrics.top)
            .padding(.bottom, PageMetrics.bottom)
        }
        .tvScrollClipDisabled()
        .ignoresSafeArea(.container, edges: underBand ? .top : [])      // the band runs up under the status bar
        .background { background }
        .modifier(BarVisibility(hidden: !keepsBar))
    }
}

extension Page {
    /// An iPhone title page: the masthead's band is at the very top.
    private var underBand: Bool { backdrop != nil && Layout.device == .phone }

    @ViewBuilder private var background: some View {
        if let backdrop, Layout.device != .phone { FocusBackdrop(backdrop) }
        else { theme.backgroundGradient.ignoresSafeArea() }
    }
}

private struct BarVisibility: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if hidden { content.hidesNavigationBar() } else { content }
    }
}

extension Page where Accessory == EmptyView {
    public init(_ title: String?, lede: String? = nil, small: Bool = false, identifier: String? = nil, keepsBar: Bool = false,
                backdrop: BaseItem? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, lede: lede, small: small, identifier: identifier, keepsBar: keepsBar, backdrop: backdrop, accessory: { EmptyView() }, content: content)
    }
}

/// A part of a page: a heading (and a line under it), then what it holds.
public struct PageSection<Accessory: View, Content: View>: View {
    let title: String?
    let subtitle: String?
    let identifier: String?
    let accessory: Accessory
    let content: Content
    @Environment(\.theme) private var theme

    public init(_ title: String?, subtitle: String? = nil, identifier: String? = nil,
                @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.identifier = identifier
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: PageMetrics.headingGap) {
            if let title {
                HStack(alignment: .center, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(title).font(.sectionTitle)
                            .tracking(BumperFonts.Tracking.sectionTitle)
                            .foregroundStyle(theme.primaryText)
                        if let subtitle {
                            Text(subtitle).font(.sectionSubtitle).foregroundStyle(theme.secondaryText).lineLimit(2)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(identifier ?? "")
                    Spacer(minLength: 0)
                    accessory
                }
            }
            content
        }
        .tvFocusSection()
    }
}

extension PageSection where Accessory == EmptyView {
    public init(_ title: String?, subtitle: String? = nil, identifier: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, subtitle: subtitle, identifier: identifier, accessory: { EmptyView() }, content: content)
    }
}

/// The page's spacing, per device.
public enum PageMetrics {
    public static let top = Layout.pick(tv: 40, mac: 24, pad: 20, phone: 12)
    public static let bottom = Layout.pick(tv: 120, mac: 60, pad: 60, phone: 40)
    /// Between a page's sections.
    public static let sectionGap = Layout.pick(tv: 64, mac: 40, pad: 36, phone: 28)
    /// From a section's heading to what it holds.
    public static let headingGap = Layout.pick(tv: 28, mac: 14, pad: 14, phone: 10)
    /// From a page's title to the line under it.
    public static let ledeGap = Layout.pick(tv: 12, mac: 8, pad: 8, phone: 4)
}

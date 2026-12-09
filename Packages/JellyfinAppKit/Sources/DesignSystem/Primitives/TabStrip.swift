public import SwiftUI

/// A choice of one among a few, as the system's top tabs look (a show's
/// seasons): the chosen one lit, the focused one white. More than fit
/// scroll inside the capsule, the chosen one kept in view.
public struct TabStrip<ID: Hashable>: View {
    public struct Tab: Identifiable {
        public let id: ID
        public let title: String
        public let identifier: String
        public init(id: ID, title: String, identifier: String) { self.id = id; self.title = title; self.identifier = identifier }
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

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            strip.padding(TabStripMetrics.inset)
                .background(theme.primaryText.opacity(0.08), in: .capsule)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    strip.padding(TabStripMetrics.inset)
                }
                .scrollIndicators(.hidden)
                .background(theme.primaryText.opacity(0.08), in: .capsule)
                .clipShape(.capsule)
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
                .onChange(of: selected) { _, now in
                    guard let now else { return }
                    withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(now, anchor: .center) }
                }
            }
        }
        .padding(.vertical, TabStripMetrics.vertical)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvFocusSection()
        .animation(.spring(duration: 0.3, bounce: 0.12), value: selected)
    }

    private var strip: some View {
        HStack(spacing: TabStripMetrics.gap) {
            ForEach(tabs) { tab in
                Button { pick(tab.id) } label: { TabFace(title: tab.title, selected: selected == tab.id) }
                    .buttonStyle(PillButtonStyle())
                    .id(tab.id)
                    .accessibilityIdentifier(tab.identifier)
                    .accessibilityAddTraits(selected == tab.id ? .isSelected : [])
            }
        }
    }
}

private struct TabFace: View {
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        Text(title)
            .font(Platform.isTV ? .callout.weight(.semibold) : .subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, TabStripMetrics.tabH)
            .padding(.vertical, TabStripMetrics.tabV)
            .foregroundStyle(focused ? Color.black : selected ? theme.primaryText : theme.secondaryText)
            .background {
                if focused { Capsule().fill(.white) } else if selected { Capsule().fill(theme.primaryText.opacity(0.16)) }
            }
            .scaleEffect(focused ? 1.06 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.15), value: focused)
            .contentShape(.capsule)
    }
}

enum TabStripMetrics {
    static let inset = Layout.pick(tv: 8, mac: 4, pad: 4, phone: 4)
    static let vertical = Layout.pick(tv: 12, mac: 4, pad: 4, phone: 4)
    static let gap = Layout.pick(tv: 6, mac: 2, pad: 2, phone: 2)
    static let tabH = Layout.pick(tv: 28, mac: 14, pad: 14, phone: 14)
    static let tabV = Layout.pick(tv: 12, mac: 7, pad: 7, phone: 7)
}

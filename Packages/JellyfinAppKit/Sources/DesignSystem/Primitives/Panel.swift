public import SwiftUI

/// A block of information on a page (a profile's numbers, its server):
/// a padded surface. On the TV it can take focus — tvOS only scrolls to
/// what can — and lifts a little when it has it.
public struct Panel<Content: View>: View {
    let content: Content
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        if Platform.isTV {
            content
                .padding(PanelMetrics.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface.opacity(focused ? 1 : Dim.secondary), in: .rect(cornerRadius: PanelMetrics.radius))
                .overlay(RoundedRectangle(cornerRadius: PanelMetrics.radius).strokeBorder(theme.accent.opacity(focused ? Dim.secondary : 0), lineWidth: 3))
                .scaleEffect(focused ? 1.03 : 1)
                .focusable()
                .focused($focused)
                .animation(Motion.focus, value: focused)
        } else {
            content
                .padding(PanelMetrics.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface.opacity(Dim.secondary), in: .rect(cornerRadius: PanelMetrics.radius))
        }
    }
}

/// How much of something, as a bar (a genre's share): no measuring, the
/// bar's fill is scaled from its leading edge.
public struct Meter: View {
    let fraction: Double
    @Environment(\.theme) private var theme

    public init(_ fraction: Double) { self.fraction = fraction }

    public var body: some View {
        Capsule().fill(theme.accent.opacity(Dim.secondary))
            .scaleEffect(x: max(0.03, min(1, fraction)), anchor: .leading)
            .frame(maxWidth: .infinity)
            .frame(height: PanelMetrics.meter)
    }
}

/// A panel's sizes, per device.
public enum PanelMetrics {
    public static let padding = Layout.pick(tv: 28, mac: 18, pad: 18, phone: 18)
    public static let radius = Layout.pick(tv: 24, mac: 18, pad: 18, phone: 18)
    public static let meter = Layout.pick(tv: 14, mac: 10, pad: 10, phone: 10)
    /// A label's column beside a meter.
    public static let label = Layout.pick(tv: 220, mac: 160, pad: 160, phone: 110)
    /// A count's column after it.
    public static let count = Layout.pick(tv: 60, mac: 40, pad: 40, phone: 40)
    /// A person's picture at the top of their page.
    public static let avatar = Layout.pick(tv: 220, mac: 112, pad: 112, phone: 96)
}

extension Font {
    /// A big number on a panel ("142").
    public static var statValue: Font { .system(size: Layout.pick(tv: 54, mac: 30, pad: 30, phone: 30), weight: .bold).monospacedDigit() }
}

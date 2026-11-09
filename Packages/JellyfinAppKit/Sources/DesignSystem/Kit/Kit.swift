public import SwiftUI

/// The component kit's catalog — Bumper's Storybook.
///
/// Every component in DesignSystem has a story: what it's for, the knobs it
/// takes (its parameters, and nothing else), and named presets (the states
/// worth seeing side by side). The catalog shows them live on each device
/// (`-kit`), where the knobs can be turned; the gallery
/// (`scripts/kit-gallery.sh`) renders every preset on every platform into
/// one page.
///
/// A screen that needs a look the kit doesn't have adds a parameter (and a
/// knob, and a preset) to the component here — it doesn't style its own.
@MainActor
public struct KitStory: Identifiable {
    /// `pill`, `card.poster`: stable, used for the gallery's file names.
    public let id: String
    /// Where it's listed ("Controls", "Cards", "Foundations").
    public let group: KitGroup
    public let name: String
    /// One or two sentences: what it's for and when to reach for it.
    public let summary: String
    public let knobs: [KitKnob]
    /// The states worth seeing side by side, as knob values over the defaults.
    public let presets: [KitPreset]
    /// How big a canvas it needs; `nil` sizes to fit.
    public let canvas: CGSize?
    private let render: @MainActor (KitValues) -> AnyView

    public init<V: View>(_ id: String, group: KitGroup, name: String, summary: String, knobs: [KitKnob] = [], presets: [KitPreset] = [],
                         canvas: CGSize? = nil, @ViewBuilder render: @escaping @MainActor (KitValues) -> V) {
        self.id = id
        self.group = group
        self.name = name
        self.summary = summary
        self.knobs = knobs
        self.presets = presets.isEmpty ? [KitPreset("Default")] : presets
        self.canvas = canvas
        self.render = { AnyView(render($0)) }
    }

    /// Every knob at its default.
    public var defaults: KitValues { KitValues(knobs.reduce(into: [:]) { $0[$1.id] = $1.defaultValue }) }

    public func values(for preset: KitPreset) -> KitValues {
        var v = defaults
        for (k, value) in preset.values { v.storage[k] = value }
        return v
    }

    public func view(_ values: KitValues) -> some View {
        render(values).environment(\.kitFocused, values.bool("focused"))
    }
}

public enum KitGroup: String, CaseIterable, Sendable {
    case foundations = "Foundations"
    case controls = "Controls"
    case lists = "Lists & panels"
    case cards = "Cards"
    case collections = "Collections"
    case media = "Media"
    case feedback = "Feedback"
}

/// One parameter of a component, as the catalog lets you turn it.
public struct KitKnob: Identifiable, Sendable {
    public enum Kind: Sendable {
        case toggle
        case choice([String])
        case text
        case number(ClosedRange<Double>, step: Double)
    }

    public let id: String
    public let label: String
    public let kind: Kind
    public let defaultValue: String

    public static func toggle(_ id: String, _ label: String, _ value: Bool = false) -> KitKnob {
        KitKnob(id: id, label: label, kind: .toggle, defaultValue: value ? "true" : "false")
    }
    public static func choice(_ id: String, _ label: String, _ options: [String], _ value: String? = nil) -> KitKnob {
        KitKnob(id: id, label: label, kind: .choice(options), defaultValue: value ?? options.first ?? "")
    }
    public static func text(_ id: String, _ label: String, _ value: String) -> KitKnob {
        KitKnob(id: id, label: label, kind: .text, defaultValue: value)
    }
    public static func number(_ id: String, _ label: String, _ range: ClosedRange<Double>, step: Double = 0.05, _ value: Double) -> KitKnob {
        KitKnob(id: id, label: label, kind: .number(range, step: step), defaultValue: String(value))
    }
    /// The kit's focused look, for components that draw their own (the TV's
    /// system highlight on cards can't be forced: focus a card to see it).
    public static let focused = toggle("focused", "Focused")
}

/// Knob values, by knob id.
public struct KitValues: Equatable, Sendable {
    public var storage: [String: String]
    public init(_ storage: [String: String] = [:]) { self.storage = storage }

    public func bool(_ id: String) -> Bool { storage[id] == "true" }
    public func string(_ id: String) -> String { storage[id] ?? "" }
    /// `nil` for an empty text knob: a parameter left out.
    public func optional(_ id: String) -> String? { storage[id].flatMap { $0.isEmpty ? nil : $0 } }
    public func double(_ id: String) -> Double { storage[id].flatMap(Double.init) ?? 0 }
}

/// A named state: knob values over the story's defaults.
public struct KitPreset: Identifiable, Sendable {
    public let name: String
    public let values: [String: String]
    public var id: String { name }
    public init(_ name: String, _ values: [String: String] = [:]) {
        self.name = name
        self.values = values
    }
}

extension EnvironmentValues {
    /// Draw the focused look whatever the system's focus says: the catalog's
    /// "Focused" knob, and the gallery's focused presets (no focus engine off
    /// the TV, and none in a snapshot).
    @Entry public var kitFocused = false
}

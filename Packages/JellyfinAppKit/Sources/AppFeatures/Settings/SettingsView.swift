import AppCore
import AVKit
import DesignSystem
import Instrumentation
import JellyfinAPI
import PlaybackCore
import StoreKit
import SwiftUI

// MARK: - Shared

func engineTitle(_ e: EnginePreference) -> String {
    switch e {
    case .automatic: "Automatic"
    case .vlc: "Always VLCKit"
    }
}

let bitrateOptions: [Int?] = [nil] + [120, 80, 40, 20, 10, 4].map { $0 * 1_000_000 }

func bitrateTitle(_ bits: Int?) -> String {
    bits.map { "\($0 / 1_000_000) Mbps" } ?? "Original"
}

struct ThemesView: View {
    @Environment(ThemeStore.self) private var store
    @Environment(\.theme) private var current
    @Environment(\.pageWidth) private var width

    /// Every theme of a family on one row where it fits (six on the TV).
    private var columns: [GridItem] {
        let fit = Int((width + Space.l) / (ThemeCard.width + Space.l))
        return Array(repeating: GridItem(.fixed(ThemeCard.width), spacing: Space.l), count: max(1, min(6, fit)))
    }

    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                PageHeader("Themes")
                if !store.isUnlocked {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Unlock Every Theme").font(.sectionTitle)
                        Text("Every theme and accent colour, for a one-time price.")
                            .foregroundStyle(.secondary)
                        HStack(spacing: Space.l) {
                            Button {
                                Task { await store.purchase() }
                            } label: {
                                Text(store.product.map { "Unlock for \($0.displayPrice)" } ?? "Unlock")
                            }
                            .disabled(store.product == nil || store.purchaseInFlight)
                            Button("Restore Purchases") { Task { await store.restore() } }
                        }
                    }
                }
                ForEach(Theme.families, id: \.name) { family in
                    VStack(alignment: .leading, spacing: Space.m) {
                        Text(family.name).font(.sectionTitle)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: Layout.cardSpacing) {
                            ForEach(family.themes) { theme in
                                ThemeCard(theme, selected: theme.id == current.id, locked: theme.isPremium && !store.isUnlocked) { store.select(theme) }
                            }
                        }
                    }
                    .tvFocusSection()
                }
                if store.isUnlocked {
                    Text("Accent Colour").font(.rowTitle)
                    HStack(spacing: Space.m) {
                        Button("Theme Default") { store.customAccentIndex = nil }
                        ForEach(Theme.accentPalette.indices, id: \.self) { i in
                            AccentSwatch(Theme.accentPalette[i], selected: store.customAccentIndex == i) { store.customAccentIndex = i }
                        }
                    }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Space.xxl)
        }
        .hidesNavigationBar()
    }
}

struct CapabilitiesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let c = app.capabilities
        List {
            Section("Hardware Video Decode") {
                row("H.264", c.h264); row("HEVC / HEVC Main10", c.hevc); row("AV1", c.av1Hardware); row("VP9", c.vp9Hardware)
            }
            Section("VLCKit") {
                Text("MKV, AVI, TS, VC-1, MPEG-2, AV1, VP9, DTS, TrueHD, FLAC, Opus, ASS/SSA, PGS, VobSub, DVB").font(.labelText)
            }
            Section("Output") {
                row("HDR Display", c.hdrEligible)
                LabeledContent("Audio Channels", value: "\(c.maxAudioChannels)")
                row("Match Content (tvOS Settings)", DisplayModeManager.matchingEnabled)
            }
        }
        .navigationTitle("Device Capabilities")
    }

    private func row(_ label: String, _ on: Bool) -> some View {
        LabeledContent(label) { Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(on ? .green : .secondary) }
    }
}

#if DEBUG
struct BudgetsView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let snapshot = Metrics.shared.snapshot()
            List(PerformanceBudget.defaults, id: \.metric) { budget in
                let verdict = budget.evaluate(snapshot[budget.metric])
                LabeledContent(budget.metric.rawValue) {
                    switch verdict {
                    case .pass(let v): Text("\(Int(v)) < \(Int(budget.limit)) ms").foregroundStyle(.green)
                    case .fail(let v): Text("\(Int(v)) ≥ \(Int(budget.limit)) ms").foregroundStyle(.red)
                    case .noData: Text("no data").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Budgets (\(PerformanceBudget.Statistic.p95.rawValue))")
    }
}
#endif

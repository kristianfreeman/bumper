import AppCore
import DesignSystem
import JellyfinAPI
import SwiftUI

/// Words for the plan: "Three things — done around 11:40 PM."
enum QueueWords {
    static func summary(_ store: QueueStore) -> String {
        let slots = store.timeline
        guard let end = slots.last?.end else { return "Nothing planned yet." }
        let count = slots.count == 1 ? "One thing" : "\(["", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight"][min(slots.count, 8)]) things"
        let endText = end.formatted(date: .omitted, time: .shortened)
        guard let doneBy = store.plan.doneBy else { return "\(count) — done around \(endText)." }
        let over = Int(end.timeIntervalSince(doneBy) / 60)
        let byText = doneBy.formatted(date: .omitted, time: .shortened)
        return over > 0 ? "\(count) — runs \(over) minutes past \(byText)." : "\(count), done by \(byText). Playback stops then."
    }

    static func time(_ slot: QueuePlan.Slot) -> String {
        slot.start.formatted(date: .omitted, time: .shortened)
    }
}

/// Home's first collection when there's a plan.
struct QueueSection: View {
    let store: QueueStore
    var available: CGFloat
    var firstCardFocus: FocusState<Bool>.Binding? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var columns: Int { Layout.columns(available, minWidth: Layout.landscapeMin, max: 4) }
    private var width: CGFloat { Layout.cardWidth(available, columns: columns) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RowHeader("Queue", subtitle: QueueWords.summary(store), identifier: "collection.queue") { QueueControls(store: store) }
            // One row, like Home's others: sideways, as far as the plan goes.
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                    ForEach(store.timeline, id: \.entry.id) { slot in
                        LandscapeCard(slot.entry.item, width: width) { app.play(slot.entry.item) }
                            .overlay(alignment: .topLeading) {
                                ArtTag(slot.entry.ambient ? "Suggested · \(QueueWords.time(slot))" : QueueWords.time(slot),
                                       symbol: slot.entry.ambient ? "sparkles" : nil, warns: slot.overruns)
                                    .padding(Space.s)
                            }
                            .contextMenu { ItemContextMenu(item: slot.entry.item) }
                            .accessibilityIdentifier("card.queue.\(slot.entry.id)")
                            .reportsFocus(slot.entry.item, row: "queue")
                            .modifier(FirstFocus(binding: slot.entry.id == store.timeline.first?.entry.id ? firstCardFocus : nil))
                    }
                }
                .scrollTargetLayout()
            }
            .homeRow()
        }
        .padding(.horizontal, Layout.horizontalMargin)
        .tvFocusSection()
    }
}

/// Play · Done by · Edit (and Clear on the plan's own page).
struct QueueControls: View {
    let store: QueueStore
    var showsEdit = true
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    var body: some View {
        HStack(spacing: Space.s) {
            if let first = store.plan.entries.first {
                Pill("Play Queue", systemImage: "play.fill", size: .small, prominent: true) { app.play(first.item) }
                    .accessibilityIdentifier("queue.play")
            }
            Menu {
                ForEach(store.doneByChoices(), id: \.self) { date in
                    Button(date.formatted(date: .omitted, time: .shortened)) { store.setDoneBy(date) }
                }
                if store.plan.doneBy != nil {
                    Button("No End Time", role: .destructive) { store.setDoneBy(nil) }
                }
            } label: {
                PillFace("Done By", detail: store.plan.doneBy?.formatted(date: .omitted, time: .shortened), size: .small, active: store.plan.doneBy != nil) {
                    PillSymbol(store.plan.doneBy == nil ? "moon.zzz" : "moon.zzz.fill", size: .small)
                }
            }
            .buttonStyle(PillButtonStyle())
            .accessibilityIdentifier("queue.doneBy")
            if showsEdit {
                Pill("Edit Queue", systemImage: "list.bullet", size: .small) { navigate(.queue) }
                    .accessibilityIdentifier("queue.edit")
            } else if !store.isEmpty {
                Pill("Clear", systemImage: "trash", size: .small) { store.replace(with: QueuePlan()) }
            }
        }
    }
}

/// The plan, as a list you can reorder.
struct QueuePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        let store = app.queue
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.s) {
                    PageHeader("Queue", lede: QueueWords.summary(store), size: .small)
                    QueueControls(store: store, showsEdit: false).padding(.top, Space.s)
                }
                .tvFocusSection()
                if store.isEmpty {
                    Text("Add things from any page with “Add to Queue” — or hold Select on a card.")
                        .font(.detailText).foregroundStyle(theme.secondaryText)
                }
                VStack(spacing: Space.s) {
                    ForEach(store.timeline, id: \.entry.id) { slot in
                        entry(slot, in: store)
                    }
                }
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.vertical, Space.xl)
        }
        .background(theme.backgroundGradient.ignoresSafeArea())
        .hidesNavigationBar()
    }
}

extension QueuePage {
    /// One thing in the plan: when it starts, what it is, and moving it or taking it out.
    private func entry(_ slot: QueuePlan.Slot, in store: QueueStore) -> some View {
        let item = slot.entry.item
        return MediaRow(item.seriesName ?? item.name ?? "",
                        subtitle: [item.seriesName != nil ? item.name : nil, "\(Int(QueuePlan.remaining(item) / 60)) min", slot.entry.ambient ? "suggested" : nil].compactMap { $0 }.joined(separator: " · "),
                        time: QueueWords.time(slot), warns: slot.overruns, artwork: item) {
            Pill("Earlier", systemImage: "arrow.up", size: .small) { store.move(slot.entry.id, by: -1) }
            Pill("Later", systemImage: "arrow.down", size: .small) { store.move(slot.entry.id, by: 1) }
            Pill(slot.entry.ambient ? "Not Now" : "Remove", systemImage: "xmark", size: .small) { store.remove(slot.entry.id) }
        }
        .tvFocusSection()
    }
}

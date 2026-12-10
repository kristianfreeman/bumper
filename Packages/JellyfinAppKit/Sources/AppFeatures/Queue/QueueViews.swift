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
    var firstCardFocus: FocusState<Bool>.Binding? = nil
    @Environment(AppModel.self) private var app

    /// A slot of the plan, by its entry.
    private struct Slot: Identifiable {
        let slot: QueuePlan.Slot
        var id: String { slot.entry.id }
    }

    var body: some View {
        let slots = store.timeline.map(Slot.init)
        PageSection("Queue", subtitle: QueueWords.summary(store), identifier: "collection.queue") {
            QueueControls(store: store)
        } content: {
            // One row, like Home's others: sideways, as far as the plan goes.
            CardRow(.wide, slots) { s, width in
                LandscapeCard(s.slot.entry.item, width: width) { app.play(s.slot.entry.item) }
                    .overlay(alignment: .topLeading) { TimeBadge(slot: s.slot).padding(Space.m) }
                    .contextMenu { ItemContextMenu(item: s.slot.entry.item) }
                    .accessibilityIdentifier("card.queue.\(s.id)")
                    .reportsFocus(s.slot.entry.item, row: "queue")
                    .modifier(FirstFocus(binding: s.id == slots.first?.id ? firstCardFocus : nil))
            }
        }
    }
}

/// Play · Done by · Edit (and Clear on the plan's own page).
struct QueueControls: View {
    let store: QueueStore
    var showsEdit = true
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate

    var body: some View {
        HStack(spacing: Space.l) {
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

private struct TimeBadge: View {
    let slot: QueuePlan.Slot
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Space.s) {
            if slot.entry.ambient { Image(systemName: "sparkles") }
            Text(slot.entry.ambient ? "Suggested · \(QueueWords.time(slot))" : QueueWords.time(slot))
        }
        .font(.labelText.weight(.bold))
        .foregroundStyle(slot.overruns ? .white : .black)
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background(slot.overruns ? Color.red.opacity(Dim.secondary) : Color.white.opacity(Dim.strong), in: .capsule)
    }
}

/// The plan, as a list you can reorder.
struct QueuePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        let store = app.queue
        Page("Queue", lede: QueueWords.summary(store), small: true) {
            QueueControls(store: store, showsEdit: false)
            if store.isEmpty {
                Text("Add things from any page with “Add to Queue” — or hold Select on a card.")
                    .font(.detailText).foregroundStyle(theme.secondaryText)
            }
            VStack(spacing: Space.l) {
                ForEach(store.timeline, id: \.entry.id) { slot in
                    QueueRow(slot: slot, store: store)
                }
            }
        }
    }
}

private struct QueueRow: View {
    let slot: QueuePlan.Slot
    let store: QueueStore
    @Environment(\.theme) private var theme

    var body: some View {
        let item = slot.entry.item
        HStack(spacing: Space.xxl) {
            Text(QueueWords.time(slot)).font(.lineTitle.monospacedDigit()).foregroundStyle(slot.overruns ? .red : theme.primaryText).frame(width: 150, alignment: .leading)
            Artwork(item: item, kind: .landscape, width: 220)
                .frame(width: 220, height: 124)
                .clipShape(.rect(cornerRadius: Radius.medium))
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(item.seriesName ?? item.name ?? "").font(.lineTitle).foregroundStyle(theme.primaryText).lineLimit(1)
                Text(Facts.join([item.seriesName != nil ? item.name : nil, "\(Int(QueuePlan.remaining(item) / 60)) min", slot.entry.ambient ? "suggested" : nil]))
                    .font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(1)
            }
            Spacer()
            HStack(spacing: Space.l) {
                Pill("Earlier", systemImage: "arrow.up", size: .small) { store.move(slot.entry.id, by: -1) }
                Pill("Later", systemImage: "arrow.down", size: .small) { store.move(slot.entry.id, by: 1) }
                Pill(slot.entry.ambient ? "Not Now" : "Remove", systemImage: "xmark", size: .small) { store.remove(slot.entry.id) }
            }
        }
        .padding(Space.l)
        .background(theme.surface.opacity(Dim.secondary), in: .rect(cornerRadius: Radius.large))
        .tvFocusSection()
    }
}

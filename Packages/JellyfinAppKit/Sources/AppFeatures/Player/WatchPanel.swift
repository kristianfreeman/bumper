import AppCore
import DesignSystem
import JellyfinAPI
import PlaybackCore
import SwiftUI

#if !os(tvOS)
/// More, off the TV — the watch page under (or beside) the picture, and the
/// sheet full screen: what it is, then Info, Up Next (what plays after this,
/// and adding to it) or Playback (when to stop), the TV's
/// More tabs.
struct WatchPanelContent: View {
    let controller: PlayerController
    /// What it is (facts and badges) at the top; side by side it's under the picture.
    var showsHeader = true
    @State private var tab: MoreTab
    @State private var adding = false

    init(controller: PlayerController, showsHeader: Bool = true, opensOn: MoreTab = .upNext) {
        self.controller = controller
        self.showsHeader = showsHeader
        _tab = State(initialValue: opensOn)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if showsHeader { WatchHeader(controller: controller) }
                Picker("Show", selection: $tab) {
                    ForEach(MoreTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("watch.tabs")
                switch tab {
                case .info:
                    WatchAbout(controller: controller)
                case .upNext:
                    UpNextList(controller: controller) { adding = true }
                case .playback:
                    PlaybackSettings(controller: controller)
                }
            }
            .padding(.horizontal, TouchMetrics.margin)     // in line with the controls
            .padding(.top, Space.l)
            .padding(.bottom, Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .sheet(isPresented: $adding) { AddToUpNextSheet(controller: controller) }
    }
}

/// What's playing: its name, "Harbor Lights · S1 · E4 · 41m · TV-14", and
/// what the file is (4K, HDR10, 5.1, CC). When it ends is by the controls.
struct WatchHeader: View {
    let controller: PlayerController

    var body: some View {
        let item = controller.item
        VStack(alignment: .leading, spacing: Space.s) {
            Text(item.name ?? "").font(.sectionTitle).lineLimit(2)
            Text(ItemAbout.facts(item)).font(.smallText).foregroundStyle(.white.opacity(Dim.secondary)).lineLimit(2)
            let badges = MediaSource.badges(controller.plan?.mediaSource ?? item.mediaSources?.first)
            if !badges.isEmpty {
                HStack(spacing: Space.s) { ForEach(badges, id: \.self) { Badge($0) } }
                    .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What plays after this one, in order, each with when it ends; tap one to
/// play it now. Then Add to Up Next.
struct UpNextList: View {
    let controller: PlayerController
    let add: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let list = controller.upNextList
        let ends = controller.upNextEnds(now: app.queue.now)
        VStack(alignment: .leading, spacing: Space.xxs) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, next in
                let words = ItemAbout.nextLines(next, after: controller.item)
                Button { app.play(next) } label: {
                    HStack(spacing: Space.m) {
                        Artwork(item: next, kind: .landscape, width: 112)
                            .frame(width: 112, height: 63)
                            .clipShape(.rect(cornerRadius: Radius.small))
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(words.title).font(.lineSubtitle.weight(.semibold)).lineLimit(2)
                            Text(detail(next, first: i == 0, ends: i < ends.count ? ends[i] : nil, words: words.detail))
                                .font(.labelText).foregroundStyle(.white.opacity(Dim.secondary)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if app.queue.contains(next.id) {
                        Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { controller.removeFromUpNext(next.id) }
                    }
                }
                .accessibilityIdentifier("upnext.\(next.id)")
            }
            if list.isEmpty {
                Text("Nothing's next. The player closes when this ends.")
                    .font(.smallText).foregroundStyle(.white.opacity(Dim.secondary))
                    .padding(.vertical, Space.s)
            }
            if controller.canAddToUpNext {
                Button(action: add) {
                    HStack(spacing: Space.m) {
                        RoundedRectangle(cornerRadius: Radius.small)
                            .strokeBorder(.white.opacity(Dim.trace), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .frame(width: 112, height: 63)
                            .overlay { Image(systemName: "plus").font(.symbol.weight(.semibold)).foregroundStyle(.white.opacity(Dim.secondary)) }
                        Text("Add to Up Next").font(.symbolSmall.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("upnext.add")
            }
        }
    }

    private func detail(_ next: BaseItem, first: Bool, ends: Date?, words: String?) -> String {
        var parts: [String] = []
        if first { parts.append("Next") } else if controller.isSuggested(next.id) { parts.append("Suggested") }
        if let words { parts.append(words) } else if let runtime = next.runtime { parts.append(Facts.runtime(runtime)) }
        if let ends { parts.append("ends \(ends.formatted(date: .omitted, time: .shortened))") }
        return parts.joined(separator: " · ")
    }
}

/// Playback: when to stop (the sleep timer) — only here, by what's playing.
private struct PlaybackSettings: View {
    let controller: PlayerController
    @Environment(AppModel.self) private var app

    var body: some View {
        let timer = app.sleepTimer
        VStack(alignment: .leading, spacing: Space.l) {
            LabeledContent("Stop Playing") {
                Picker("Stop Playing", selection: Binding(get: { timer.mode }, set: { mode in
                    if mode == .off { timer.reset() } else { timer.set(mode) }
                })) {
                    Text("Off").tag(SleepTimer.Mode.off)
                    ForEach(SleepTimer.presets, id: \.self) { m in Text(SleepTimer.stopTitle(m)).tag(SleepTimer.Mode.minutes(m)) }
                    Text(SleepTimer.afterTitle(controller.item.kind)).tag(SleepTimer.Mode.endOfItem)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("option.sleep")
            }
            if let left = timer.shortLabel {
                Text("Stops in \(left)").font(.labelText.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.top, Space.xs)
    }
}

/// About: what happens (spoiler-safe), and who's in it.
private struct WatchAbout: View {
    let controller: PlayerController

    var body: some View {
        let item = controller.item
        VStack(alignment: .leading, spacing: Space.l) {
            ItemAbout(controller: controller, showsName: false, showsSide: false)
            if let starring = ItemAbout.starring(item) {
                credit("Starring", starring)
            }
            if let director = ItemAbout.director(item) {
                credit("Directed by", director)
            }
        }
    }

    private func credit(_ label: String, _ names: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(label).font(.labelText).foregroundStyle(.white.opacity(Dim.secondary))
            Text(names).font(.smallText.weight(.semibold))
        }
    }
}

/// Add to Up Next: the rest of the show, things like it, and what's next
/// in your other shows; + adds to the end, ✓ takes it out again.
struct AddToUpNextSheet: View {
    let controller: PlayerController
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let sections = controller.addSections
                if sections.isEmpty {
                    Text("Nothing to suggest yet.").foregroundStyle(.secondary)
                }
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.items, id: \.id) { other in row(other) }
                    }
                }
            }
            .navigationTitle("Add to Up Next")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .frame(minWidth: TouchMetrics.sheetMinWidth, minHeight: TouchMetrics.sheetMinHeight)
        .accessibilityIdentifier("upnext.sheet")
    }

    private func row(_ other: BaseItem) -> some View {
        let queued = app.queue.contains(other.id)
        let automatic = controller.isAutomatic(other.id)
        return HStack(spacing: Space.m) {
            Artwork(item: other, kind: .landscape, width: 96)
                .frame(width: 96, height: 54)
                .clipShape(.rect(cornerRadius: Radius.small))
            VStack(alignment: .leading, spacing: Space.xxs) {
                let words = ItemAbout.nextLines(other, after: controller.item)
                Text(words.title).font(.lineSubtitle.weight(.semibold)).lineLimit(2)
                if let detail = words.detail ?? other.runtime.map(Facts.runtime) {
                    Text(detail).font(.labelText).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if automatic {
                Text("Plays next").font(.labelText.weight(.semibold)).foregroundStyle(.secondary)
            } else {
                Button { controller.toggleUpNext(other) } label: {
                    Image(systemName: queued ? "checkmark.circle.fill" : "plus.circle")
                        .font(.symbolLarge)
                        .symbolRenderingMode(.hierarchical)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(queued ? "Take \(other.name ?? "it") out of Up Next" : "Add \(other.name ?? "it") to Up Next")
                .accessibilityIdentifier("upnext.toggle.\(other.id)")
            }
        }
    }
}
#endif

public import SwiftUI

/// The kit's catalog, in the app (`-kit`): every component, live, with its
/// knobs to turn and its presets side by side. The same on the TV, iPhone,
/// iPad and Mac, each at its own sizes.
public struct KitCatalogView: View {
    /// Inside the app, a component opens through the app's own navigation
    /// (its stack holds only its routes: a link to a view there does
    /// nothing). Left out (`-kit`, at the top), the catalog has its own stack.
    let open: ((String) -> Void)?
    @State private var path: [String] = []
    @State private var themeId = Theme.bumper.id

    public init(open: ((String) -> Void)? = nil) { self.open = open }

    private var theme: Theme { Theme.all.first { $0.id == themeId } ?? .bumper }

    public var body: some View {
        if open != nil {
            list
        } else {
            NavigationStack(path: $path) {
                list.navigationDestination(for: String.self) { KitStoryView(id: $0) }
            }
            // The catalog's own chrome follows the theme being looked at.
            .preferredColorScheme(theme.colorScheme)
        }
    }

    private func show(_ id: String) {
        if let open { open(id) } else { path.append(id) }
    }

    private var list: some View {
        List {
            Section {
                Picker("Theme", selection: $themeId) {
                    ForEach(Theme.all) { Text($0.name).tag($0.id) }
                }
            } footer: {
                Text("\(KitStory.all.count) components · \(KitStory.all.reduce(0) { $0 + $1.presets.count }) presets · \(KitSnapshot.deviceName)")
            }
            ForEach(KitGroup.allCases, id: \.self) { group in
                let stories = KitStory.all.filter { $0.group == group }
                if !stories.isEmpty {
                    Section(group.rawValue) {
                        ForEach(stories) { story in
                            Button { show(story.id) } label: {
                                LabeledContent(story.name) { Image(systemName: "chevron.forward").foregroundStyle(.tertiary) }
                            }
                            .accessibilityIdentifier("kit.\(story.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Component Kit")
    }
}

/// One component's page, by story id (what the app's route opens).
public struct KitStoryView: View {
    let id: String
    public init(id: String) { self.id = id }
    public var body: some View {
        if let story = KitStory.all.first(where: { $0.id == id }) { KitStoryPage(story: story, theme: .bumper) }
    }
}

/// One component: live, its knobs, and its presets as pictures.
struct KitStoryPage: View {
    let story: KitStory
    let theme: Theme
    @State private var values: KitValues
    @State private var tiles: [(KitPreset, CGImage)] = []

    init(story: KitStory, theme: Theme) {
        self.story = story
        self.theme = theme
        _values = State(initialValue: story.defaults)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(story.name).font(.system(size: Layout.pageTitleSmall, weight: .bold))
                    Text(story.summary).font(.detailText).foregroundStyle(.secondary)
                    Text(story.id).font(.labelText.monospaced()).foregroundStyle(.tertiary)
                }
                ScrollView(.horizontal) {
                    KitCanvas(story: story, values: values, theme: theme)
                        .clipShape(.rect(cornerRadius: 16))
                }
                .scrollClipDisabled()
                if !story.knobs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Knobs").font(.sectionTitle)
                        ForEach(story.knobs) { knob in
                            KnobEditor(knob: knob, value: Binding(get: { values.storage[knob.id] ?? knob.defaultValue },
                                                                  set: { values.storage[knob.id] = $0 }))
                        }
                        Button("Reset") { values = story.defaults }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Presets").font(.sectionTitle)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: story.canvas == nil ? Layout.landscapeWidth : 10_000), spacing: Layout.cardSpacing, alignment: .topLeading)],
                              alignment: .leading, spacing: Layout.cardSpacing) {
                        ForEach(tiles, id: \.0.id) { preset, image in
                            Button { values = story.values(for: preset) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Image(decorative: image, scale: 2).clipShape(.rect(cornerRadius: 12))
                                    Text(preset.name).font(.labelText.weight(.semibold))
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .padding(Layout.horizontalMargin)
        }
        .background(theme.backgroundGradient.ignoresSafeArea())
        .foregroundStyle(theme.primaryText)
        .navigationTitle(story.name)
        .task {
            tiles = story.presets.compactMap { preset in
                KitSnapshot.image(story, story.values(for: preset), theme: theme).map { (preset, $0) }
            }
        }
    }
}

/// A knob, as the platform's own control for it.
private struct KnobEditor: View {
    let knob: KitKnob
    @Binding var value: String

    var body: some View {
        switch knob.kind {
        case .toggle:
            Toggle(knob.label, isOn: Binding(get: { value == "true" }, set: { value = $0 ? "true" : "false" }))
        case .choice(let options):
            Picker(knob.label, selection: $value) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        case .text:
            LabeledContent(knob.label) {
                TextField(knob.label, text: $value)
                    #if !os(tvOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
            }
        case .number(let range, let step):
            let number = Binding(get: { Double(value) ?? range.lowerBound }, set: { value = String(($0 / step).rounded() * step) })
            LabeledContent(knob.label) {
                HStack(spacing: 12) {
                    Button("−") { number.wrappedValue = max(range.lowerBound, number.wrappedValue - step * 2) }
                    Text(number.wrappedValue.formatted(.number.precision(.fractionLength(0...2)))).monospacedDigit().frame(minWidth: 60)
                    Button("+") { number.wrappedValue = min(range.upperBound, number.wrappedValue + step * 2) }
                    #if !os(tvOS)
                    Slider(value: number, in: range).frame(maxWidth: 260)
                    #endif
                }
            }
        }
    }
}

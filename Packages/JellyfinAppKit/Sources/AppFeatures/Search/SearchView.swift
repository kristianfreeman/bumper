import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

/// One search for everything: titles that match what you typed, and — when
/// it describes something ("funny 80s films I haven't seen") — the library
/// filtered to it, above them, with a way into the full collection.
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var results: [BaseItem] = []
    @State private var searching = false
    @State private var understood: Understood?

    struct Understood: Equatable {
        let words: String
        let filter: CollectionFilter
        let items: [BaseItem]
        let fromService: Bool
    }

    private var grouped: [(String, [BaseItem], CardKind)] {
        [
            // Films and shows first; episodes (a show's name matches dozens) last.
            ("Movies", results.filter { $0.kind == .movie }, .poster),
            ("Shows", results.filter { $0.kind == .series }, .poster),
            ("Playlists", results.filter { $0.kind == .playlist }, .poster),
            ("Collections", results.filter { $0.kind == .boxSet }, .poster),
            ("Videos", results.filter { $0.kind == .video }, .wide),
            ("Episodes", results.filter { $0.kind == .episode }, .wide),
        ].filter { !$0.1.isEmpty }
    }

    var body: some View {
        Page(Platform.isTV ? nil : "Search", keepsBar: true) {      // the TV's keyboard heads its own
            if let understood, understood.words == term {
                UnderstoodSection(understood: understood)
            }
            ForEach(grouped, id: \.0) { title, items, kind in
                PageSection(title) {
                    CardRow(kind, items) { item, width in card(item, kind: kind, width: width) }
                }
            }
            if !query.isEmpty && results.isEmpty && understood == nil {
                Group {
                    if searching {
                        WaitingCards(.poster, count: 6, row: true)
                            .accessibilityIdentifier("search.loading")
                    } else {
                        EmptyState("No Results", symbol: "magnifyingglass", message: "Nothing matches “\(query)”. Check the spelling, or try a title, a person or a genre.")
                    }
                }
            }
        }
        .onAppear {
            // Tests: `-searchQuery <words>` types for you.
            let args = ProcessInfo.processInfo.arguments
            if query.isEmpty, let i = args.firstIndex(of: "-searchQuery"), i + 1 < args.count { query = args[i + 1] }
        }
        .searchable(text: $query, prompt: "Titles, or what you're in the mood for")
        .task(id: query) {
            // Debounce keystrokes; the task is cancelled by the next one.
            let term = term
            guard term.count >= 2, let client = app.session?.client else { results = []; understood = nil; return }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                let page = try await client.search(term)
                guard !Task.isCancelled else { return }
                results = page.items
                // What each kind found, and its first few: "21" finding only episodes was this line's question.
                let kinds: [ItemKind] = [.movie, .series, .playlist, .boxSet, .video, .episode]
                TraceFile.write("search", "“\(term)”: " + kinds.map { kind in
                    let found = page.items.filter { $0.kind == kind }
                    return "\(kind.rawValue) \(found.count)" + (found.isEmpty ? "" : " (\(found.prefix(3).compactMap(\.name).joined(separator: ", ")))")
                }.joined(separator: " · "))
            } catch {
                TraceFile.write("search", "“\(term)”: failed (\(error.localizedDescription))")
            }
            // Reading the words waits for a pause in typing (each new set of words is a lookup).
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await understand(term, client: client)
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    private func understand(_ term: String, client: JellyfinClient) async {
        let everything = CollectionFilter(base: ItemQuery(includeItemTypes: [.movie, .series]), libraryName: "Everything")
        guard case .filter(let filter, _, let fromService) = await app.search.understand(term, in: everything), !Task.isCancelled else {
            understood = nil
            return
        }
        var q = filter.query
        q.limit = 40
        let items = ((try? await client.items(q).items) ?? []).filter { filter.matches($0) }
        guard !Task.isCancelled else { return }
        TraceFile.write("search", "“\(term)” → \(filter.sentence) (\(items.count))")
        understood = Understood(words: term, filter: filter, items: Array(items.prefix(8)), fromService: fromService)
    }

    @ViewBuilder
    private func card(_ item: BaseItem, kind: CardKind, width: CGFloat) -> some View {
        if kind == .wide {
            LandscapeCard(item, width: width, kind: .still) { app.select(item, navigate: navigate) }
                .contextMenu { ItemContextMenu(item: item) }
        } else {
            PosterCard(item, width: width) { app.select(item, navigate: navigate) }
                .contextMenu { ItemContextMenu(item: item) }
        }
    }
}

/// "Movies · unwatched · comedy · from the 1980s" — eight of them, and the rest.
private struct UnderstoodSection: View {
    let understood: SearchView.Understood
    @Environment(\.navigate) private var navigate

    var body: some View {
        PageSection(understood.filter.parts.map(understood.filter.text).joined(separator: " · ").capitalizedFirst,
                    subtitle: understood.items.isEmpty ? "Nothing in your library fits that yet."
                        : "From your \(understood.filter.libraryName == "Everything" ? "library" : understood.filter.libraryName.lowercased()).",
                    identifier: "search.understood") {
            if !understood.items.isEmpty {
                Pill("View All", systemImage: "square.grid.2x2", size: .small) {
                    navigate(.grid(GridSpec(title: understood.words.capitalizedFirst, filter: understood.filter)))
                }
                .accessibilityIdentifier("search.viewAll")
            }
        } content: {
            if !understood.items.isEmpty {
                ItemGrid(kind: .poster, items: understood.items)
            }
        }
        .accessibilityValue(understood.fromService ? "service" : "device")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

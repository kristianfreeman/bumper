public import SwiftUI

/// A long A-to-Z list's letters down its side (every artist, every film):
/// tap one — or, on a touch screen, run a finger down them — to jump there.
/// On the TV they're a column you move into from the page's right edge.
///
/// Put it on the `Page` (outside its scroll), with the list's ids and names
/// in the list's order. Rows are found by their ids (a `LineList`'s or a
/// `CardGrid`'s `ForEach` ids already are). A list that loads in pages
/// passes `more`: a letter not loaded yet loads on until it is, then jumps.
public struct LetterIndex: ViewModifier {
    let firsts: [String: AnyHashable]
    let shows: Bool
    let more: ((String) async -> Void)?
    @State private var pending: String?
    @State private var current: String?

    /// The letters, in order, and "#" for names that start with anything else.
    public static let letters = ["#"] + (UnicodeScalar("A").value...UnicodeScalar("Z").value).map { String(UnicodeScalar($0)!) }

    /// A list shorter than this scrolls fine without one.
    public static let minimum = 30

    public init<ID: Hashable>(_ entries: [(id: ID, name: String)], complete: Bool, more: ((String) async -> Void)? = nil) {
        var firsts: [String: AnyHashable] = [:]
        for entry in entries {
            let letter = Self.letter(entry.name)
            if firsts[letter] == nil { firsts[letter] = AnyHashable(entry.id) }
        }
        self.firsts = firsts
        self.shows = entries.count >= Self.minimum || !complete
        self.more = complete ? nil : more
    }

    /// Where a name files: its first letter, past a leading "The", "A" or
    /// "An" (as the server sorts), without accents; "#" for anything else.
    public static func letter(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespaces)
        for article in ["The ", "A ", "An "] where s.count > article.count && s.lowercased().hasPrefix(article.lowercased()) {
            s = String(s.dropFirst(article.count))
            break
        }
        let first = s.prefix(1).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        return letters.contains(first) && first != "#" ? first : "#"
    }

    public func body(content: Content) -> some View {
        if shows {
            ScrollViewReader { proxy in
                content
                    .overlay(alignment: .trailing) { strip(proxy) }
                    .onChange(of: firsts) { _, firsts in
                        if let letter = pending, let id = firsts[letter] { pending = nil; proxy.scrollTo(id, anchor: .top) }
                    }
            }
        } else {
            content
        }
    }

    private func strip(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            ForEach(Self.letters, id: \.self) { letter in
                LetterButton(letter: letter, here: firsts[letter] != nil || more != nil) { jump(to: letter, proxy) }
            }
        }
        .padding(.vertical, Space.s)
        .tvFocusSection()
        .modifier(RunAlong(count: Self.letters.count) { i in
            let letter = Self.letters[i]
            if letter != current { current = letter; jump(to: letter, proxy) }
        })
        .padding(.trailing, LetterIndexMetrics.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Letters")
    }

    private func jump(to letter: String, _ proxy: ScrollViewProxy) {
        if let id = firsts[letter] {
            proxy.scrollTo(id, anchor: .top)
        } else if let more {
            pending = letter
            Task { await more(letter) }
        } else if let next = Self.letters.drop(while: { $0 != letter }).first(where: { firsts[$0] != nil }), let id = firsts[next] {
            proxy.scrollTo(id, anchor: .top)          // none under this letter: the next that has some
        }
    }
}

private struct LetterButton: View {
    let letter: String
    let here: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Text(letter).font(.letterIndex)
                .frame(width: LetterIndexMetrics.width, height: LetterIndexMetrics.height)
                .contentShape(.rect)
        }
        .buttonStyle(LetterStyle(here: here))
        .accessibilityIdentifier("letter.\(letter)")
    }

    private struct LetterStyle: ButtonStyle {
        let here: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : here ? theme.accent : theme.tertiaryText)
                .background(Circle().fill(focused ? Color.white : Color.clear))
                .scaleEffect(focused ? Layout.cardLift : 1)
                .animation(Motion.focus, value: focused)
        }
    }
}

/// A touch screen: a finger run down the letters jumps as it goes.
private struct RunAlong: ViewModifier {
    let count: Int
    let at: (Int) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { drag in
                let i = Int((drag.location.y - Space.s) / LetterIndexMetrics.height)
                at(min(max(0, i), count - 1))
            }
        )
        #else
        content
        #endif
    }
}

extension Font {
    /// A letter in a long list's index.
    public static var letterIndex: Font { .system(size: Layout.pick(tv: 22, mac: 11, pad: 12, phone: 11), weight: .semibold).monospacedDigit() }
}

/// The letter index's sizes, per device.
public enum LetterIndexMetrics {
    public static let width = Layout.pick(tv: 44, mac: 18, pad: 22, phone: 18)
    public static let height = Layout.pick(tv: 30, mac: 15, pad: 18, phone: 16)
    /// From the screen's edge.
    public static let inset = Layout.pick(tv: 12, mac: 2, pad: 2, phone: 0)
}

extension View {
    /// Letters down a long A-to-Z list's side to jump along it (see `LetterIndex`).
    public func letterIndex<ID: Hashable>(_ entries: [(id: ID, name: String)], complete: Bool = true, more: ((String) async -> Void)? = nil) -> some View {
        modifier(LetterIndex(entries, complete: complete, more: more))
    }
}

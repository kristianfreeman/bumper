public import SwiftUI

/// A long A-to-Z list's letters down its side (every artist, every film):
/// tap one — or, on a touch screen, run a finger down them — to jump there.
/// On the TV they're a column you move into from the page's right edge.
///
/// Put it on the `Page` (outside its scroll), with the list's ids and names
/// in the list's order. Generic over `ID` so `ScrollViewProxy.scrollTo`
/// matches `ForEach` / `.id(_:)` identities with the exact type (never
/// type-erased to `AnyHashable`, which SwiftUI's `ScrollViewProxy` drops).
///
/// A list that loads in pages passes `more`: a letter not loaded yet jumps
/// straight there via the server (or loads through to it), then scrolls to
/// the first matching item (or the nearest available letter).
/// Helpers and constants for the A-to-Z side index (`View.letterIndex(...)`).
public enum LetterIndex {
    /// The letters, in order, and "#" for names that start with anything else.
    public static let letters = ["#"] + (UnicodeScalar("A").value...UnicodeScalar("Z").value).map { String(UnicodeScalar($0)!) }

    /// A list shorter than this scrolls fine without one.
    public static let minimum = 30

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

    /// The best item id to scroll to for `letter`: the exact letter if present,
    /// else the next available letter after it, else the last available before it.
    public static func resolve<ID: Hashable>(_ letter: String, in firsts: [String: ID]) -> ID? {
        if let exact = firsts[letter] { return exact }
        guard let idx = letters.firstIndex(of: letter) else { return firsts.values.first }
        if let next = letters[idx...].first(where: { firsts[$0] != nil }), let id = firsts[next] { return id }
        if let prev = letters[..<idx].reversed().first(where: { firsts[$0] != nil }), let id = firsts[prev] { return id }
        return nil
    }

    /// Whether `letter` precedes `other` in index order (`#`, `A`…`Z`).
    public static func precedes(_ a: String, _ b: String) -> Bool {
        (letters.firstIndex(of: a) ?? 0) < (letters.firstIndex(of: b) ?? 0)
    }
}

/// Generic `ViewModifier` behind `View.letterIndex(...)`. Kept generic over
/// `ID` so `ScrollViewProxy.scrollTo` matches `ForEach` / `.id(_:)` identities
/// with the exact type (never type-erased to `AnyHashable`).
public struct LetterIndexModifier<ID: Hashable>: ViewModifier {
    let firsts: [String: ID]
    let shows: Bool
    let complete: Bool
    let activeLetter: String?
    let onJump: ((ID) -> Void)?
    let more: ((String) async -> Void)?

    @State private var pending: String?
    @State private var loadingLetter: String?
    @State private var highlighted: String?
    @State private var scrubbing: String?
    @State private var jumpSettled = 0
    @State private var jumpTask: Task<Void, Never>?

    public init(_ entries: [(id: ID, name: String)], complete: Bool, activeLetter: String? = nil,
                onJump: ((ID) -> Void)? = nil, more: ((String) async -> Void)? = nil) {
        var firsts: [String: ID] = [:]
        for entry in entries {
            let letter = LetterIndex.letter(entry.name)
            if firsts[letter] == nil { firsts[letter] = entry.id }
        }
        self.firsts = firsts
        self.complete = complete
        self.activeLetter = activeLetter
        self.onJump = onJump
        self.shows = entries.count >= LetterIndex.minimum || !complete || activeLetter != nil
        self.more = (complete && activeLetter == nil) ? nil : more
    }

    public func body(content: Content) -> some View {
        if shows {
            ScrollViewReader { proxy in
                content
                    .overlay(alignment: .trailing) { strip(proxy) }
                    .onChange(of: jumpSettled) { _, _ in finishPending(proxy) }
                    .onChange(of: firsts) { _, _ in
                        if loadingLetter == nil { finishPending(proxy) }
                    }
                    .onDisappear { jumpTask?.cancel() }
            }
        } else {
            content
        }
    }

    private func finishPending(_ proxy: ScrollViewProxy) {
        guard let letter = pending else { return }
        pending = nil
        if let id = LetterIndex.resolve(letter, in: firsts) {
            proxy.scrollTo(id, anchor: .top)
            onJump?(id)
        }
    }

    private func strip(_ proxy: ScrollViewProxy) -> some View {
        let current = loadingLetter ?? scrubbing ?? activeLetter ?? highlighted
        return HStack(alignment: .center, spacing: Space.m) {
            if let callout = loadingLetter ?? scrubbing {
                LetterCallout(letter: callout)
                    .transition(.opacity)
            }
            VStack(spacing: 0) {
                ForEach(LetterIndex.letters, id: \.self) { letter in
                    let available = firsts[letter] != nil || more != nil
                    LetterButton(letter: letter, here: available, active: current == letter) {
                        jump(to: letter, proxy)
                    }
                }
            }
            .padding(.vertical, Space.s)
            .padding(.horizontal, Space.xxs)
            .background(StripBackdrop())
            .tvFocusSection()
            .modifier(RunAlong(count: LetterIndex.letters.count, onLetter: { i in
                let letter = LetterIndex.letters[i]
                if letter != scrubbing {
                    scrubbing = letter
                    jump(to: letter, proxy)
                }
            }, onEnd: {
                scrubbing = nil
            }))
        }
        .animation(Motion.focus, value: loadingLetter ?? scrubbing)
        .padding(.trailing, LetterIndexMetrics.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Letters")
    }

    private func jump(to letter: String, _ proxy: ScrollViewProxy) {
        highlighted = letter
        // Need a server jump when a remote/paged jump is active and the user
        // picks a letter earlier than the loaded slice, OR when the list isn't
        // complete and this letter isn't loaded yet.
        let beforeSlice = activeLetter.map { LetterIndex.precedes(letter, $0) } ?? false
        let needsMore = more != nil && (beforeSlice || (!complete && firsts[letter] == nil))
        if needsMore, let more {
            jumpTask?.cancel()
            pending = letter
            loadingLetter = letter
            jumpTask = Task {
                await more(letter)
                guard !Task.isCancelled else { return }
                loadingLetter = nil
                await Task.yield()
                jumpSettled += 1
            }
        } else {
            jumpTask?.cancel()
            loadingLetter = nil
            pending = nil
            if let id = LetterIndex.resolve(letter, in: firsts) {
                proxy.scrollTo(id, anchor: .top)
                onJump?(id)
            }
        }
    }
}

private struct StripBackdrop: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Capsule().fill(theme.surface.opacity(Dim.strong))
    }
}

private struct LetterCallout: View {
    let letter: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(letter)
            .font(.sectionTitle.monospacedDigit())
            .foregroundStyle(theme.colorScheme == .light ? .white : .black)
            .frame(width: LetterIndexMetrics.callout, height: LetterIndexMetrics.callout)
            .background(theme.accent, in: Circle())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct LetterButton: View {
    let letter: String
    let here: Bool
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(letter).font(.letterIndex)
                .frame(width: LetterIndexMetrics.width, height: LetterIndexMetrics.height)
                .contentShape(.rect)
        }
        .buttonStyle(LetterStyle(here: here, active: active))
        .accessibilityIdentifier("letter.\(letter)")
    }

    private struct LetterStyle: ButtonStyle {
        let here: Bool
        let active: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : active ? (theme.colorScheme == .light ? Color.white : Color.black) : here ? theme.accent : theme.tertiaryText)
                .background(Circle().fill(focused ? Color.white : active ? theme.accent : Color.clear))
                .scaleEffect(focused ? Layout.cardLift : 1)
                .animation(Motion.focus, value: focused)
        }
    }
}

/// A touch screen: a finger run down the letters jumps as it goes.
private struct RunAlong: ViewModifier {
    let count: Int
    let onLetter: (Int) -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { drag in
                    let i = Int((drag.location.y - Space.s) / LetterIndexMetrics.height)
                    onLetter(min(max(0, i), count - 1))
                }
                .onEnded { _ in onEnd() }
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
    public static let width = Layout.pick(tv: 44, mac: 20, pad: 24, phone: 20)
    public static let height = Layout.pick(tv: 30, mac: 16, pad: 19, phone: 17)
    public static let callout = Layout.pick(tv: 84, mac: 44, pad: 52, phone: 48)
    /// From the screen's edge.
    public static let inset = Layout.pick(tv: 14, mac: 8, pad: 6, phone: 2)
}

extension View {
    /// Letters down a long A-to-Z list's side to jump along it (see `LetterIndex`).
    public func letterIndex<ID: Hashable>(
        _ entries: [(id: ID, name: String)],
        complete: Bool = true,
        activeLetter: String? = nil,
        onJump: ((ID) -> Void)? = nil,
        more: ((String) async -> Void)? = nil
    ) -> some View {
        modifier(LetterIndexModifier(entries, complete: complete, activeLetter: activeLetter, onJump: onJump, more: more))
    }
}

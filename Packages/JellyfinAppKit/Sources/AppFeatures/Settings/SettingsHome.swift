import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import PlaybackCore
import SwiftUI

/// Settings on one page: who's signed in, then a few short sections of
/// lines — the name and what it does, its value at the end, as the TV's own
/// Settings. A switch flips where it is; a choice opens a row of options
/// under its section (no pages to dig through). Only the full theme gallery and
/// the device report are pages of their own.
struct SettingsView: View {
    /// A section to start at (deep links: `-route settings:subtitles`).
    var start: String? = nil
    @Environment(AppModel.self) private var app
    @Environment(ThemeStore.self) private var themes
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @Environment(\.openURL) private var openURL
    @State private var editing: String?
    @State private var preview: (setting: String, option: String)?
    @Environment(\.pageWidth) private var width
    @State private var cleared = false
    @State private var confirmSignOut = false
    @State private var confirmRemoveDownloads = false
    @State private var sendingDiagnostics = false
    @State private var diagnosticsResult: String?
    @FocusState private var focus: SettingsFocus?

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        formBody
        #endif
    }

    /// The TV: lines, a choice opening a row of options under its section.
    private var tvBody: some View {
        @Bindable var settings = app.settings
        return ScrollViewReader { proxy in
            Page("Settings") {
                AccountCard(confirmSignOut: $confirmSignOut)
                    .id("account")
                section("watching", "Watching", "Episodes, intros and theme songs.", watchingTiles(settings))
                libraries(settings)
                subtitles(settings)
                section("picture", "Picture and Sound", "How videos play.", pictureTiles(settings))
                look
                if let store = app.downloads { storage(store, settings) }
                section("audiobooks", "Audiobooks", "How books play.", audiobookTiles(settings))
                section("about", "About", "\(Brand.displayName) \(Brand.version) (\(Brand.build))", aboutTiles(settings))
            }
            .onAppear {
                guard let start else { return }
                // Focus decides where a tvOS page sits: put it in the section
                // (scrolling alone is undone by focus landing on Sign Out).
                let first = ["watching": "autoplay", "libraries": app.libraryPlan?.libraries.first(where: \.placement.canShow).map { "library.\($0.id)" } ?? "", "subtitles": "subMode", "picture": "bitrate", "audiobooks": "rate", "about": "capabilities"][start]
                Task {
                    for _ in 0..<6 {
                        try? await Task.sleep(for: .milliseconds(80))
                        if let first { focus = .tile(first) }
                        proxy.scrollTo(start, anchor: .top)
                    }
                }
            }
        }
        .tvExitCommand(perform: editing == nil ? nil : { close() })
        .confirmationDialog("Sign out of \(app.session?.server.name ?? "this server")?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { app.signOut() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Diagnostics", isPresented: Binding(get: { diagnosticsResult != nil }, set: { if !$0 { diagnosticsResult = nil } })) {
            Button("OK") { diagnosticsResult = nil }
        } message: {
            Text(diagnosticsResult ?? "")
        }
    }

    // MARK: Libraries

    /// A switch for every library the app plays (libraries of things it
    /// can't play — e-books, comics — aren't listed at all).
    private func libraryTiles(_ settings: AppSettings) -> [SettingTile] {
        let shown = shownLibraries
        return shown.map { lib -> SettingTile in
            SettingTile.toggle("library.\(lib.id)", lib.item.name ?? "Library", Self.symbol(for: lib.item), libraryLine(lib),
                    Binding(get: { !settings.hiddenLibraries.contains(lib.id) },
                            set: { shown in if shown { settings.hiddenLibraries.remove(lib.id) } else { settings.hiddenLibraries.insert(lib.id) } }))
        } + (shown.count < 2 ? [] : [
            .action("libraries.showAll", "Show All", "eye", "Every library, back where it goes.", value: nil) {
                settings.hiddenLibraries.subtract(shown.map(\.id))
            },
            .action("libraries.hideAll", "Hide All", "eye.slash", "Just Home and Search.", value: nil) {
                settings.hiddenLibraries.formUnion(shown.map(\.id))
            },
        ])
    }

    /// The libraries the app can show (hidden or not).
    private var shownLibraries: [SidebarPlan.Library] {
        (app.libraryPlan?.libraries ?? []).filter { $0.placement.canShow }
    }

    /// What's left when every library is hidden: said, so an empty sidebar
    /// isn't a surprise.
    private func librariesLede(_ settings: AppSettings) -> String {
        let all = shownLibraries.map(\.id)
        guard !all.isEmpty, settings.hiddenLibraries.isSuperset(of: all) else { return "Choose which libraries show up." }
        return "Every library is hidden: you'll have Home and Search, with Continue Watching and Next Up from all of them."
    }

    /// "612 films", "12 collections · on the Movies page", "Hidden" — what's
    /// in it, and where it is when that isn't a tab of its own.
    private func libraryLine(_ lib: SidebarPlan.Library) -> String {
        if lib.placement == .hidden { return "Hidden" }
        let count = app.libraryCounts[lib.id].map { LibraryWords.count($0, of: lib.item.collectionType) }
        let place: String? = switch lib.placement {
        case .more: "under More"
        case .audiobooks: "in Audiobooks"
        case .collectionsRow: "on the Movies page"
        case .homeRow: "on Home"
        default: nil
        }
        let line = Facts.join([count, place])
        return line.isEmpty ? " " : line.prefix(1).uppercased() + line.dropFirst()
    }

    /// What the switch does — and, when the Apple TV itself has Match
    /// Content off, that nothing will switch until it's on there too.
    static func matchDetail(on: Bool) -> String {
        #if os(tvOS)
        if on && !DisplayModeManager.matchingEnabled {
            return "Also turn on Match Content in Apple TV Settings."
        }
        #endif
        return "Switches your TV to suit each video."
    }

    static func symbol(for library: BaseItem) -> String {
        switch library.collectionType {
        case "movies": "film"
        case "tvshows": "play.tv"
        case "boxsets": "square.stack"
        case "books": "headphones"
        case "homevideos": "video"
        case "musicvideos": "music.note.tv"
        case "playlists": "list.and.film"
        case "music": "music.note"
        case "livetv": "antenna.radiowaves.left.and.right"
        case "photos": "photo"
        default: "folder"
        }
    }

    /// The TV: a line per library (a switch).
    @ViewBuilder
    private func libraries(_ settings: AppSettings) -> some View {
        let tiles = libraryTiles(settings)
        if !tiles.isEmpty {
            section("libraries", "Libraries", librariesLede(settings), tiles)
        }
    }

    // MARK: Sections

    private func section(_ id: String, _ title: String, _ lede: String, _ tiles: [SettingTile], single: Bool = false) -> some View {
        PageSection(title, subtitle: lede) {
            VStack(alignment: .leading, spacing: PageMetrics.headingGap) {
                LineList(tiles, single: single) { line($0) }
                choices(for: tiles)
            }
        }
        .id(id)
    }

    /// One setting: its symbol, name and what it does, its value at the end.
    private func line(_ tile: SettingTile) -> some View {
        Line(tile.title, subtitle: tile.detail, leading: .symbol(tile.symbol), opens: tile.opens,
             detail: tile.valueText.isEmpty ? nil : tile.valueText) { activate(tile) }
            .focused($focus, equals: .tile(tile.id))
            .accessibilityIdentifier("setting.\(tile.id)")
            .accessibilityValue(tile.valueText)
    }

    /// The open choice's options, under its section.
    @ViewBuilder
    private func choices(for tiles: [SettingTile]) -> some View {
        if let editing, let tile = tiles.first(where: { $0.id == editing }), case .choice(let options, let current, _) = tile.kind {
            ScrollingControlRow {
                    ForEach(options, id: \.key) { option in
                        Pill(option.title, systemImage: option.key == current ? "checkmark" : "circle", size: .small,
                             active: option.key == current, alwaysShowsTitle: true) { pick(tile, option.key) }
                            .focused($focus, equals: .option(tile.id, option.key))
                            .onFocused { preview = (tile.id, option.key) }
                            .accessibilityIdentifier("setting.\(tile.id).\(option.key)")
                    }
            }
            .id(editing)
            .onAppear { focusCurrent(of: tile) }
        }
    }

    // MARK: The settings (one list; tiles on the TV, a form elsewhere)

    private func watchingTiles(_ settings: AppSettings) -> [SettingTile] {
        @Bindable var settings = settings
        var tiles: [SettingTile] = [
            .toggle("autoplay", "Play Next Episode", "forward.end", "Plays the next episode when the credits start.", $settings.autoplayNextEpisode),
            .toggle("intros", "Skip Intros", "forward", "Skips intros and recaps for you.", $settings.skipIntrosAutomatically),
            .choice("continue", "Keep in Continue Watching", "clock.arrow.circlepath", "After that, it leaves the row (it still resumes).",
                    options: ContinueWatchingWindow.allCases.map { ($0.rawValue, $0.title) },
                    current: settings.continueWatchingWindow.rawValue) {
                        settings.continueWatchingWindow = ContinueWatchingWindow(rawValue: $0) ?? .week
                        app.continueWatchingChanged()
                    },
            .toggle("spoilers", "Hide Spoilers", "eye.slash", "Hides details of episodes you haven't seen.", $settings.hideSpoilers),
            .choice("music", "Theme Music", "music.note", "Plays the theme song on a show's page.",
                    options: [("off", "Off"), ("shows", "Shows"), ("all", "Shows and Movies")],
                    current: !settings.playThemeMusic ? "off" : settings.themeMusicForMovies ? "all" : "shows") { v in
                        settings.playThemeMusic = v != "off"
                        settings.themeMusicForMovies = v == "all"
                    },
        ]
        if settings.playThemeMusic {
            tiles.append(.toggle("themesOnline", "Find Missing Theme Songs", "globe", "Looks online when your server has none.", $settings.onlineThemeFallback))
        }
        // The phone remote (no Mac: it neither answers nor looks for TVs).
        if !Platform.isMac {
            tiles.append(Platform.isTV
                ? .toggle("remote", "iPhone Remote", "iphone", "Lets your iPhone or iPad control this TV.", $settings.allowRemote)
                : .toggle("remote", "Apple TV Remote", "appletvremote.gen4", "Play to and control your Apple TV.", $settings.allowRemote))
        }
        return tiles
    }

    private func pictureTiles(_ settings: AppSettings) -> [SettingTile] {
        @Bindable var settings = settings
        return [
            .choice("bitrate", "Maximum Bitrate", "speedometer", "Your server lowers anything above this.",
                    options: bitrateOptions.map { (bitrateKey($0), bitrateTitle($0)) },
                    current: bitrateKey(settings.maxBitrate)) { settings.maxBitrate = Int($0) },
            .toggle("match", "Match Frame Rate and Range", "tv", Self.matchDetail(on: settings.matchContent), $settings.matchContent),
            .toggle("atmos", "Dolby Atmos Passthrough", "hifispeaker", "Sends Dolby audio straight to your receiver.", $settings.preferPassthrough),
            .toggle("noTranscode", "Disable Transcoding", "bolt.slash", "Never asks your server to convert: every video plays as it is, as well as this device can. Disc images (.iso) won't play.", $settings.disableTranscoding),
            .toggle("speakers", "Speakers Button", "airplay.audio", "Puts Speakers in the player, to pick AirPlay speakers or the TV.", $settings.speakersButton),
        ]
    }

    private func audiobookTiles(_ settings: AppSettings) -> [SettingTile] {
        @Bindable var settings = settings
        return [
            .choice("rate", "Speed", "gauge.with.dots.needle.50percent", "Voices keep their pitch at any speed.",
                    options: audiobookRates.map { (String($0), rateTitle($0)) },
                    current: String(settings.audiobookRate)) { settings.audiobookRate = Double($0) ?? 1 },
            .toggle("smart", "Smart Speed", "waveform", "Shortens silences to save time.", $settings.smartSpeed),
        ]
    }

    // MARK: Storage (downloads; not on the TV)

    private func storageTiles(_ store: DownloadStore, _ settings: AppSettings) -> [SettingTile] {
        let count = store.records.values.filter(\.isDone).count
        var tiles: [SettingTile] = [
            .link("downloads", "Downloads", "arrow.down.circle",
                  "\(DownloadWords.bytes(store.bytesUsed)) used\(store.freeBytes.map { ", \(DownloadWords.bytes($0)) free" } ?? "").",
                  value: count == 0 ? "None" : String(count)) { navigate(.downloads) },
        ]
        tiles.append(.choice("downloadQuality", "Download Quality", "dial.medium", "The size used when you download.",
                             options: DownloadPreset.allCases.map { ($0.rawValue, $0.title) }, current: settings.downloadQuality) { settings.downloadQuality = $0 })
        if Layout.device == .phone || Layout.device == .pad {
            tiles.append(.toggle("cellular", "Download on Cellular", "antenna.radiowaves.left.and.right", "When off, downloads wait for Wi-Fi.",
                                 Binding(get: { settings.downloadsOverCellular }, set: { settings.downloadsOverCellular = $0; store.allowsCellular = $0 })))
        }
        if !store.records.isEmpty {
            tiles.append(.action("removeDownloads", "Remove All Downloads", "trash", "Frees \(DownloadWords.bytes(store.bytesUsed)).", value: nil) { confirmRemoveDownloads = true })
        }
        return tiles
    }

    private func storage(_ store: DownloadStore, _ settings: AppSettings) -> some View {
        let tiles = storageTiles(store, settings)
        return section("storage", "Storage", "What's downloaded to this \(DownloadWords.device).", tiles)
            .confirmationDialog("Remove every download?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
                Button("Remove All", role: .destructive) { store.remove(Array(store.records.keys)) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They stay in your library; only this \(DownloadWords.device)'s copies go.")
            }
    }

    // MARK: Subtitles: a live preview beside the tiles

    private func subtitleTiles(_ settings: AppSettings) -> [SettingTile] {
        [
            .choice("subMode", "Show Subtitles", "captions.bubble", "When subtitles turn on.",
                    options: [SubtitleMode.always, .serverDefault, .forcedOnly, .off].map { ($0.rawValue, $0.title) },
                    current: settings.subtitleMode.rawValue) { settings.subtitleMode = SubtitleMode(rawValue: $0) ?? .always },
            .choice("subStyle", "Style", "textformat", "How subtitles look.",
                    options: SubtitleStyle.allCases.map { ($0.rawValue, $0.title) },
                    current: settings.subtitleStyle.rawValue) { settings.subtitleStyle = SubtitleStyle(rawValue: $0) ?? .classic },
            .choice("subFont", "Font", "character", "Styled subtitles keep their own font.",
                    options: SubtitleFont.allCases.map { ($0.rawValue, $0.title) },
                    current: settings.subtitleFont.rawValue) { settings.subtitleFont = SubtitleFont(rawValue: $0) ?? .system },
            .choice("subSize", "Size", "textformat.size", "Relative to the screen.",
                    options: SubtitleSize.options.map { (String($0.scale), $0.title) },
                    current: String(SubtitleSize.options.min { abs($0.scale - settings.subtitleScale) < abs($1.scale - settings.subtitleScale) }?.scale ?? 1)) {
                        settings.subtitleScale = Double($0) ?? 1
                    },
        ]
    }

    private func subtitles(_ settings: AppSettings) -> some View {
        let tiles = subtitleTiles(settings)
        // While choosing, the focused option shows in the preview.
        let previewing = editing != nil ? preview : nil
        let style = previewing?.setting == "subStyle" ? SubtitleStyle(rawValue: previewing!.option) ?? settings.subtitleStyle : settings.subtitleStyle
        let font = previewing?.setting == "subFont" ? SubtitleFont(rawValue: previewing!.option) ?? settings.subtitleFont : settings.subtitleFont
        let scale = previewing?.setting == "subSize" ? Double(previewing!.option) ?? settings.subtitleScale : settings.subtitleScale
        let half = ((width - Space.xxl) / 2).rounded(.down)
        return PageSection("Subtitles", subtitle: "\(style.title) · \(font.title) · \(SubtitleSize.title(for: scale)).") {
            VStack(alignment: .leading, spacing: PageMetrics.headingGap) {
                HStack(alignment: .top, spacing: Space.xxl) {
                    SubtitlePreview(style: style, scale: scale, font: font, width: half)
                    LineList(tiles, single: true) { line($0) }
                }
                choices(for: tiles)
            }
        }
        .id("subtitles")
    }

    // MARK: Look: themes right here

    private var look: some View {
        PageSection("Look", subtitle: "\(themes.theme.name) — \(themes.theme.tagline)") {
            ScrollingControlRow {
                    ForEach(Theme.signature) { t in
                        Button { themes.select(t) } label: {
                            ThemePreview(theme: t, selected: t.id == theme.id, locked: t.isPremium && !themes.isUnlocked)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("setting.theme.\(t.id)")
                    }
                    Button { navigate(.settings("themes")) } label: {
                        VStack(alignment: .leading, spacing: Space.l) {
                            Image(systemName: "square.grid.3x3.fill").font(.symbolLarge)
                                .frame(width: 240, height: 135)
                                .background(theme.surface, in: .rect(cornerRadius: Radius.medium))
                            Text("All Themes").font(.detailText.weight(.semibold))
                            Text("\(Theme.all.count) themes and accents").font(.fineText).foregroundStyle(theme.secondaryText)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("settings.themes")
            }
        }
        .id("look")
    }

    private func aboutTiles(_ settings: AppSettings) -> [SettingTile] {
        @Bindable var settings = settings
        var tiles: [SettingTile] = []
        // The TV's sidebar has no room for you (seven tabs at most): your page is here.
        if Platform.isTV {
            tiles.append(.link("profile", "Profile", "person.crop.circle", "Your sleep timer, stats and sign-in.", value: app.session?.account.userName) { navigate(.profile) })
        }
        tiles += [
            .link("capabilities", "Device Capabilities", "cpu", Platform.isTV ? "What this Apple TV can play." : "What this \(DownloadWords.device) can play.", value: app.capabilities.hdrEligible ? "HDR" : "SDR") { navigate(.settings("capabilities")) },
            .choice("engine", "Player", "play.rectangle", engineHelp(settings.enginePreference),
                    options: [(EnginePreference.automatic.rawValue, "Automatic"), (EnginePreference.vlc.rawValue, "Always VLCKit")],
                    current: settings.enginePreference.rawValue) { settings.enginePreference = EnginePreference(rawValue: $0) ?? .automatic },
            .toggle("hud", "Performance Overlay", "gauge.with.dots.needle.67percent", "Shows playback stats on screen.", $settings.showPerformanceHUD),
            .action("caches", "Clear Caches", "trash", "Frees space. Artwork reloads from your server.", value: cleared ? "Cleared" : nil) {
                Task { await ImagePipeline.shared.removeAll(); await ContentCache.shared.removeAll(); cleared = true }
            },
            .action("diagnostics",
                    app.hasPendingCrashReport ? "Send Crash Diagnostics" : "Send Diagnostics",
                    "stethoscope",
                    app.hasPendingCrashReport
                        ? "Includes logs from the last crash (no passwords or addresses)."
                        : "Uploads anonymized playback and connection logs (no passwords or server addresses).",
                    value: sendingDiagnostics ? "Sending…" : (app.hasPendingCrashReport ? "Ready" : nil)) {
                guard !sendingDiagnostics else { return }
                sendingDiagnostics = true
                Task {
                    defer { sendingDiagnostics = false }
                    do {
                        let code = try await app.sendDiagnostics()
                        diagnosticsResult = "Sent. Share code \(code) when reporting an issue."
                    } catch {
                        diagnosticsResult = error.localizedDescription
                    }
                }
            },
            // The TV has no browser: the address is there to type elsewhere.
            .link("support", "Help & Support", "questionmark.circle", "Questions answered, and how to reach us.",
                  value: "playbumper.com") { openURL(Brand.supportURL) },
            .link("source", "Source Code", "chevron.left.forwardslash.chevron.right", "Bumper is open source.", value: Brand.sourceCodeURL.host() ?? "") { openURL(Brand.sourceCodeURL) },
        ]
        #if DEBUG
        tiles.append(.link("budgets", "Performance Budgets", "stopwatch", "Debug builds only.", value: nil) { navigate(.settings("budgets")) })
        #endif
        return tiles
    }

    // MARK: Behaviour

    private func activate(_ tile: SettingTile) {
        switch tile.kind {
        case .toggle(let binding): binding.wrappedValue.toggle()
        case .choice: editing = editing == tile.id ? nil : tile.id
        case .action(_, let run), .link(_, let run): run()
        }
    }

    private func pick(_ tile: SettingTile, _ key: String) {
        if case .choice(_, _, let set) = tile.kind { set(key) }
        close(focusing: tile.id)
    }

    private func close(focusing id: String? = nil) {
        let target = id ?? editing
        // Focus goes back to the tile while the row is still there: a row
        // that goes first takes focus with it, and tvOS picks somewhere else
        // (up past the subtitle preview, into Libraries).
        if let target { focus = .tile(target) }
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            editing = nil
            preview = nil
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(40))
                if let target, focus != .tile(target) { focus = .tile(target) }
            }
        }
    }

    private func focusCurrent(of tile: SettingTile) {
        guard case .choice(_, let current, _) = tile.kind else { return }
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                guard editing == tile.id else { return }
                if case .option(tile.id, _) = focus { return }
                focus = .option(tile.id, current)
            }
        }
    }

    private func engineHelp(_ e: EnginePreference) -> String {
        e == .automatic ? "Apple's player when it can, VLC for the rest."
                        : "VLC for everything. No AirPlay or Picture in Picture."
    }
}

enum SettingsFocus: Hashable { case tile(String), option(String, String) }

private let audiobookRates: [Double] = [0.8, 1.0, 1.1, 1.2, 1.3, 1.5, 1.75, 2.0, 2.5]
private func rateTitle(_ r: Double) -> String { r == 1 ? "Normal" : "\(r.formatted(.number.precision(.fractionLength(0...2))))×" }
private func bitrateKey(_ bits: Int?) -> String { bits.map(String.init) ?? "original" }

/// One setting on the page.
struct SettingTile: Identifiable {
    enum Kind {
        case toggle(Binding<Bool>)
        case choice(options: [(key: String, title: String)], current: String, set: (String) -> Void)
        case action(value: String?, run: () -> Void)
        case link(value: String?, run: () -> Void)
    }
    let id: String
    let title: String
    let symbol: String
    let detail: String
    let kind: Kind

    /// A choice or a link opens something; a switch or an action doesn't.
    var opens: Bool {
        switch kind {
        case .choice, .link: true
        case .toggle, .action: false
        }
    }

    var valueText: String {
        switch kind {
        case .toggle(let b): b.wrappedValue ? "On" : "Off"
        case .choice(let options, let current, _): options.first { $0.key == current }?.title ?? ""
        case .action(let value, _), .link(let value, _): value ?? ""
        }
    }

    static func toggle(_ id: String, _ title: String, _ symbol: String, _ detail: String, _ binding: Binding<Bool>) -> SettingTile {
        SettingTile(id: id, title: title, symbol: symbol, detail: detail, kind: .toggle(binding))
    }
    static func choice(_ id: String, _ title: String, _ symbol: String, _ detail: String, options: [(String, String)], current: String,
                       set: @escaping (String) -> Void) -> SettingTile {
        SettingTile(id: id, title: title, symbol: symbol, detail: detail, kind: .choice(options: options.map { (key: $0.0, title: $0.1) }, current: current, set: set))
    }
    static func action(_ id: String, _ title: String, _ symbol: String, _ detail: String, value: String?, run: @escaping () -> Void) -> SettingTile {
        SettingTile(id: id, title: title, symbol: symbol, detail: detail, kind: .action(value: value, run: run))
    }
    static func link(_ id: String, _ title: String, _ symbol: String, _ detail: String, value: String?, run: @escaping () -> Void) -> SettingTile {
        SettingTile(id: id, title: title, symbol: symbol, detail: detail, kind: .link(value: value, run: run))
    }
}

/// Who's signed in: switch, approve another device, sign out.
private struct AccountCard: View {
    @Binding var confirmSignOut: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var approving = false
    @State private var editingAddresses = false

    var body: some View {
        if let session = app.session {
            HStack(spacing: Space.xxxl) {
                UserAvatar(size: 150)
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(session.account.userName).font(.sectionTitle).foregroundStyle(theme.primaryText)
                    Text("\(session.server.name) · \(session.server.url.isOnLocalNetwork ? "Local" : "Remote") · \(session.server.url.host() ?? session.server.url.absoluteString)\(session.server.version.map { " · Jellyfin \($0)" } ?? "")")
                        .font(.detailText).foregroundStyle(theme.secondaryText)
                    HStack(spacing: Space.l) {
                        ForEach(app.accounts.accounts.filter { $0.id != session.id }) { other in
                            Pill("Switch to \(other.userName)", systemImage: "person.2", size: .small, alwaysShowsTitle: true) { app.switchAccount(other.id) }
                        }
                        Pill("Server Addresses", systemImage: "globe", size: .small, alwaysShowsTitle: true) {
                            editingAddresses = true
                        }
                        .accessibilityIdentifier("settings.serverAddresses")
                        Pill("Add Account", systemImage: "person.badge.plus", size: .small, alwaysShowsTitle: true) {
                            app.addingAccount = true
                        }
                        .accessibilityIdentifier("settings.addAccount")
                        Pill("Approve a Device", systemImage: "iphone.and.arrow.forward", size: .small, alwaysShowsTitle: true) {
                            approving = true
                        }
                        .accessibilityIdentifier("settings.approve")
                        Pill("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", size: .small, alwaysShowsTitle: true) { confirmSignOut = true }
                            .accessibilityIdentifier("settings.signOut")
                    }
                    .padding(.top, Space.l)
                }
                Spacer()
            }
            .padding(PanelMetrics.padding)
            .background(theme.surface.opacity(Dim.tertiary), in: .rect(cornerRadius: PanelMetrics.radius))
            .tvFocusSection()
            .approvesDevices(isPresented: $approving)
            .sheet(isPresented: $editingAddresses) {
                ServerAddressesSheet()
                    .environment(app)
                    .environment(\.theme, theme)
            }
        }
    }
}

/// Manages local (home LAN) and remote (internet) addresses for the active
/// server so Bumper can switch between them automatically.
private struct ServerAddressesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var input = ""
    @State private var statusMessage: String?
    @State private var busy = false

    private struct AddressRow: Identifiable {
        let url: URL
        let active: Bool
        var id: String { url.absoluteString }
    }

    var body: some View {
        let server = app.session?.server
        let rows: [AddressRow] = (server?.allURLs ?? []).enumerated().map { idx, url in
            AddressRow(url: url, active: idx == 0)
        }
        return Page("Server Addresses", lede: "\(Brand.displayName) prefers your home network when reachable and switches to your remote address automatically when you’re away.", small: true) {
            if !rows.isEmpty {
                LineList(rows, single: true) { row in
                    Line(
                        row.url.absoluteString,
                        subtitle: row.url.isOnLocalNetwork ? "Home network (Local)" : "Internet (Remote)",
                        leading: .symbol(row.url.isOnLocalNetwork ? "house" : "globe"),
                        detail: row.active ? "Active" : "Use"
                    ) {
                        if !row.active { app.selectServerAddress(row.url) }
                    }
                    .accessibilityIdentifier("settings.address.\(row.url.host() ?? row.id)")
                }
            }
            ControlRow {
                Pill("Add Address", systemImage: "plus", prominent: true, alwaysShowsTitle: true) { input = ""; adding = true }
                    .accessibilityIdentifier("settings.addresses.add")
                if rows.count > 1 {
                    Pill("Auto-Detect Best", systemImage: "arrow.triangle.2.circlepath", alwaysShowsTitle: true) {
                        guard !busy else { return }
                        busy = true
                        Task {
                            defer { busy = false }
                            let res = await app.resolveServerAddress()
                            switch res {
                            case .switched(let url): statusMessage = "Switched to \(url.host() ?? url.absoluteString)."
                            case .keptCurrent: statusMessage = "Already using the best reachable address."
                            case .unreachable: statusMessage = "Couldn’t reach any saved address right now."
                            }
                        }
                    }
                }
                if let server, let removable = server.alternateURLs.first {
                    Pill("Remove \(removable.host() ?? "Alternate")", systemImage: "trash", alwaysShowsTitle: true) {
                        app.removeServerAddress(removable)
                    }
                }
                Pill("Done", systemImage: "checkmark", alwaysShowsTitle: true) { dismiss() }
            }
        }
        .alert("Add Server Address", isPresented: $adding) {
            TextField("https://jellyfin.example.com", text: $input)
                .textContentType(.URL)
                .onSubmit { submit() }
            Button("Connect") { submit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a remote HTTPS address or local IP for \(server?.name ?? "your server").")
        }
        .alert(statusMessage ?? "", isPresented: Binding(get: { statusMessage != nil }, set: { if !$0 { statusMessage = nil } })) {
            Button("OK") { statusMessage = nil }
        }
    }

    private func submit() {
        let raw = input
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await app.addServerAddress(raw, makeActive: true)
                input = ""
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}


// MARK: - Approve a device (Quick Connect, the other way round)

/// Another device (a new TV, phone, Mac) shows a code; entering it here
/// signs that one in as you.
private struct ApproveDevice: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var app
    @State private var code = ""
    @State private var result: String?

    func body(content: Content) -> some View {
        content
            .alert("Approve a device", isPresented: $isPresented) {
                TextField("Code", text: $code)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Button("Approve") { approve() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Enter the code the other device shows to sign it in as \(app.session?.account.userName ?? "you").")
            }
            .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
                Button("OK") { result = nil }
            }
            .onChange(of: isPresented) { _, open in if open { code = "" } }
    }

    private func approve() {
        let digits = code.filter(\.isNumber)
        guard !digits.isEmpty, let client = app.session?.client else { return }
        Task {
            do {
                try await client.quickConnectAuthorize(code: digits)
                result = "Approved. The other device is signing in."
            } catch {
                result = "That code didn't work. Check it, or start again on the other device."
            }
        }
    }
}

extension View {
    fileprivate func approvesDevices(isPresented: Binding<Bool>) -> some View { modifier(ApproveDevice(isPresented: isPresented)) }
}


// MARK: - iPhone, iPad and Mac: a native form

#if !os(tvOS)
extension SettingsView {
    /// The same settings as the TV's tiles, as the platform's own grouped
    /// form: real switches and menus, the help under each.
    var formBody: some View {
        @Bindable var settings = app.settings
        return ScrollViewReader { proxy in formContent(settings, proxy) }
    }

    private func formContent(_ settings: AppSettings, _ proxy: ScrollViewProxy) -> some View {
        Form {
            Section {
                FormAccount(confirmSignOut: $confirmSignOut)
            } header: {
                Text("Settings").font(.pageTitle).foregroundStyle(theme.primaryText).textCase(nil)
                    .padding(.bottom, Space.s)
            }
            formSection("Watching", watchingTiles(settings))
            formLibraries(settings)
            Section {
                SubtitlePreview(style: settings.subtitleStyle, scale: settings.subtitleScale, font: settings.subtitleFont, width: min(560, max(240, width - 40)))
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                ForEach(subtitleTiles(settings)) { row($0) }
            } header: { Text("Subtitles") }
            // Frame-rate matching and passthrough are the TV's.
            formSection("Picture and Sound", pictureTiles(settings).filter { $0.id != "match" && $0.id != "atmos" })
            Section {
                ForEach(Theme.signature) { t in
                    Button { themes.select(t) } label: {
                        HStack(spacing: Space.l) {
                            Circle().fill(t.accent).frame(width: 22, height: 22)
                                .overlay { Circle().strokeBorder(.white.opacity(Dim.trace), lineWidth: 1) }
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(t.name).foregroundStyle(theme.primaryText)
                                Text(t.tagline).font(.smallText).foregroundStyle(theme.secondaryText)
                            }
                            Spacer()
                            if t.isPremium && !themes.isUnlocked { Image(systemName: "lock.fill").foregroundStyle(theme.secondaryText) }
                            if t.id == theme.id { Image(systemName: "checkmark").foregroundStyle(theme.accent) }
                        }
                    }
                    .accessibilityIdentifier("setting.theme.\(t.id)")
                }
                linkRow("All Themes", "square.grid.3x3", value: "\(Theme.all.count)") { navigate(.settings("themes")) }
            } header: { Text("Look") }
            if let store = app.downloads {
                formSection("Storage", storageTiles(store, settings))
                    .confirmationDialog("Remove every download?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
                        Button("Remove All", role: .destructive) { store.remove(Array(store.records.keys)) }
                        Button("Cancel", role: .cancel) {}
                    }
            }
            formSection("Audiobooks", audiobookTiles(settings))
            Section {
                ForEach(aboutTiles(settings)) { row($0) }
            } header: { Text("About") } footer: {
                Text("\(Brand.displayName) \(Brand.version) (\(Brand.build))")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            guard let start else { return }
            Task { try? await Task.sleep(for: .milliseconds(300)); withAnimation { proxy.scrollTo(start, anchor: .top) } }
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundGradient.ignoresSafeArea())
        .tint(theme.accent)
        .hidesNavigationBar()
        .confirmationDialog("Sign out of \(app.session?.server.name ?? "this server")?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { app.signOut() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Diagnostics", isPresented: Binding(get: { diagnosticsResult != nil }, set: { if !$0 { diagnosticsResult = nil } })) {
            Button("OK") { diagnosticsResult = nil }
        } message: {
            Text(diagnosticsResult ?? "")
        }
    }

    @ViewBuilder private func formLibraries(_ settings: AppSettings) -> some View {
        let tiles = libraryTiles(settings)
        if !tiles.isEmpty {
            Section {
                ForEach(tiles) { row($0) }
            } header: { Text("Libraries") } footer: {
                Text(librariesLede(settings) + " Hidden libraries stay on your server.")
            }
            .id("libraries")
        }
    }

    private func formSection(_ title: String, _ tiles: [SettingTile]) -> some View {
        Section {
            ForEach(tiles) { row($0) }
        } header: { Text(title) }
    }

    /// One setting as a row: a switch, a menu, or a button.
    @ViewBuilder private func row(_ tile: SettingTile) -> some View {
        switch tile.kind {
        case .toggle(let binding):
            Toggle(isOn: binding) { label(tile) }
                .accessibilityIdentifier("setting.\(tile.id)")
        case .choice(let options, let current, let set):
            Picker(selection: Binding(get: { current }, set: set)) {
                ForEach(options, id: \.key) { Text($0.title).tag($0.key) }
            } label: { label(tile) }
            .pickerStyle(.menu)
            .accessibilityIdentifier("setting.\(tile.id)")
        case .action(let value, let run):
            Button(role: tile.id.hasPrefix("remove") ? .destructive : nil, action: run) {
                HStack(alignment: .firstTextBaseline) {
                    label(tile)
                    Spacer()
                    if let value {
                        Text(value)
                            .font(.smallText)
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .accessibilityIdentifier("setting.\(tile.id)")
        case .link(let value, let run):
            linkRow(tile.title, tile.symbol, detail: tile.detail, value: value, run: run)
                .accessibilityIdentifier("setting.\(tile.id)")
        }
    }

    private func label(_ tile: SettingTile) -> some View {
        Label {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(tile.title).foregroundStyle(tile.id.hasPrefix("remove") ? .red : theme.primaryText)
                Text(tile.detail).font(.smallText).foregroundStyle(theme.secondaryText)
            }
        } icon: {
            Image(systemName: tile.symbol).foregroundStyle(theme.accent)
        }
    }

    private func linkRow(_ title: String, _ symbol: String, detail: String? = nil, value: String?, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(title).foregroundStyle(theme.primaryText)
                        if let detail { Text(detail).font(.smallText).foregroundStyle(theme.secondaryText) }
                    }
                } icon: { Image(systemName: symbol).foregroundStyle(theme.accent) }
                Spacer()
                if let value { Text(value).foregroundStyle(theme.secondaryText) }
                Image(systemName: "chevron.right").font(.smallText.weight(.semibold)).foregroundStyle(theme.secondaryText.opacity(Dim.secondary))
            }
        }
    }
}

/// Who's signed in, as form rows: the account, then what you can do with it.
private struct FormAccount: View {
    @Binding var confirmSignOut: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var approving = false
    @State private var editingAddresses = false

    var body: some View {
        if let session = app.session {
            HStack(spacing: Space.l) {
                UserAvatar(size: 60)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(session.account.userName).font(.sectionTitle).foregroundStyle(theme.primaryText)
                    Text("\(session.server.name) · \(session.server.url.isOnLocalNetwork ? "Local" : "Remote")").font(.lineSubtitle).foregroundStyle(theme.secondaryText)
                    Text("\(session.server.url.host() ?? session.server.url.absoluteString)\(session.server.version.map { " · Jellyfin \($0)" } ?? "")")
                        .font(.smallText).foregroundStyle(theme.secondaryText)
                }
            }
            .padding(.vertical, Space.s)
            ForEach(app.accounts.accounts.filter { $0.id != session.id }) { other in
                Button("Switch to \(other.userName)", systemImage: "person.2") { app.switchAccount(other.id) }
            }
            Button("Server Addresses", systemImage: "globe") { editingAddresses = true }
                .accessibilityIdentifier("settings.serverAddresses")
                .sheet(isPresented: $editingAddresses) {
                    ServerAddressesSheet()
                        .environment(app)
                        .environment(\.theme, theme)
                }
            Button("Add Account", systemImage: "person.badge.plus") { app.addingAccount = true }
                .accessibilityIdentifier("settings.addAccount")
            Button("Approve a Device", systemImage: "iphone.and.arrow.forward") { approving = true }
                .accessibilityIdentifier("settings.approve")
                .approvesDevices(isPresented: $approving)
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmSignOut = true }
                .accessibilityIdentifier("settings.signOut")
        }
    }
}
#endif

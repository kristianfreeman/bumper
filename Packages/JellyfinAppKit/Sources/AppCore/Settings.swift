public import Foundation
public import Observation

/// Which backend plays an item. `.automatic` is right for almost everyone.
public enum EnginePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    /// AVPlayer when the item meets its rules (MP4/MOV/HLS · H.264/HEVC ·
    /// AAC/AC-3/E-AC-3 · no subtitles or WebVTT), VLCKit for everything else.
    case automatic
    /// VLCKit for every direct-playable item (diagnostics).
    case vlc

    public var id: String { rawValue }
}

public enum SubtitleMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case serverDefault, always, forcedOnly, off
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .always: "On"
        case .serverDefault: "Server Default"
        case .forcedOnly: "Forced Only"
        case .off: "Off"
        }
    }
}

/// Text subtitle look. (Bitmap subtitles — PGS, VobSub — are drawn as authored.)
public enum SubtitleStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// White, soft shadow. Reads well on almost anything.
    case classic
    /// White with a crisp black edge — best over bright, busy scenes.
    case outline
    /// White on a dark box — maximum legibility.
    case boxed
    /// Yellow with an edge, the DVD-era favourite.
    case yellow
    /// Lighter weight, faint shadow — least intrusive.
    case light

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .classic: "Classic"
        case .outline: "Outline"
        case .boxed: "Boxed"
        case .yellow: "Yellow"
        case .light: "Light"
        }
    }
}

/// Typeface for text subtitles (SRT, WebVTT…). Styled ASS/SSA keeps the
/// fonts it was authored with, including ones embedded in the file.
public enum SubtitleFont: String, Codable, Sendable, CaseIterable, Identifiable {
    case system, helvetica, avenir, futura, times, courier

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: "San Francisco"
        case .helvetica: "Helvetica Neue"
        case .avenir: "Avenir Next"
        case .futura: "Futura"
        case .times: "Times New Roman"
        case .courier: "Courier New"
        }
    }

    /// Font family both renderers look up (nil: the system font).
    public var family: String? { self == .system ? nil : title }
}

/// Text subtitle size presets (scale factor on the base size).
public enum SubtitleSize {
    public static let options: [(title: String, scale: Double)] = [("Small", 0.8), ("Medium", 1.0), ("Large", 1.2), ("Extra Large", 1.4)]
    public static func title(for scale: Double) -> String {
        options.min { abs($0.scale - scale) < abs($1.scale - scale) }?.title ?? "Medium"
    }
}

/// User preferences, persisted to UserDefaults. Each property writes through
/// on change; reads are plain stored-property reads (no defaults lookup on
/// hot paths).
@MainActor
@Observable
public final class AppSettings {
    /// Preferences that belong to a person (isolated per Jellyfin account and
    /// synced via iCloud). Everything else belongs to the device itself.
    public static let userScopedKeys: Set<String> = SettingsSync.keys

    public static func storageKey(for key: String, accountId: String?) -> String {
        guard let accountId, userScopedKeys.contains(key) else { return key }
        return "account.\(accountId).\(key)"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public private(set) var accountId: String?
    /// iCloud: your preferences on your other devices (nil in tests, -mock).
    @ObservationIgnored public var sync: SettingsSync?
    /// Applying another device's change or switching accounts: don't push back.
    @ObservationIgnored private var applyingRemote = false

    public var enginePreference: EnginePreference { didSet { save(enginePreference.rawValue, "playback.engine") } }
    /// Bits per second; nil = unlimited (LAN).
    public var maxBitrate: Int? { didSet { defaults.set(maxBitrate, forKey: "playback.maxBitrate") } }
    /// Match the TV's frame rate and dynamic range to the content.
    public var matchContent: Bool { didSet { save(matchContent, "playback.matchContent") } }
    /// A Speakers button in the player (AirPlay speakers, a HomePod, the TV),
    /// in place of tvOS's Control Center. This device's own: it's about
    /// where this room's sound goes.
    public var speakersButton: Bool { didSet { save(speakersButton, "player.speakersButton") } }
    /// Pass Dolby Atmos / multichannel bitstreams through when the receiver supports it.
    public var preferPassthrough: Bool { didSet { save(preferPassthrough, "playback.passthrough") } }
    public var subtitleMode: SubtitleMode { didSet { save(subtitleMode.rawValue, "subtitles.mode") } }
    public var subtitleScale: Double { didSet { save(subtitleScale, "subtitles.scale") } }
    public var subtitleStyle: SubtitleStyle { didSet { save(subtitleStyle.rawValue, "subtitles.style") } }
    public var subtitleFont: SubtitleFont { didSet { save(subtitleFont.rawValue, "subtitles.font") } }
    /// Audiobooks: voice speed (pitch kept) and Smart Speed (shorter silences).
    public var audiobookRate: Double { didSet { save(audiobookRate, "audiobooks.rate") } }
    public var smartSpeed: Bool { didSet { save(smartSpeed, "audiobooks.smartSpeed") } }
    public var autoplayNextEpisode: Bool { didSet { save(autoplayNextEpisode, "playback.autoplayNext") } }
    public var skipIntrosAutomatically: Bool { didSet { save(skipIntrosAutomatically, "playback.autoSkipIntro") } }
    /// Developer HUD with live perf metrics + budgets.
    public var showPerformanceHUD: Bool { didSet { save(showPerformanceHUD, "debug.perfHUD") } }
    public var themeId: String { didSet { save(themeId, "appearance.theme") } }
    /// Custom accent override index (nil = theme's own accent).
    public var customAccentIndex: Int? { didSet { saveOptional(customAccentIndex, "appearance.accent") } }
    /// Series theme songs on detail pages.
    public var playThemeMusic: Bool { didSet { save(playThemeMusic, "detail.themeMusic") } }
    public var themeMusicForMovies: Bool { didSet { save(themeMusicForMovies, "detail.themeMusicMovies") } }
    /// No theme on the server → Plex's public TV theme archive (by TVDB id).
    public var onlineThemeFallback: Bool { didSet { save(onlineThemeFallback, "detail.themeMusicOnline") } }
    /// Unwatched episodes: blurred stills, no descriptions.
    public var hideSpoilers: Bool { didSet { save(hideSpoilers, "browse.hideSpoilers") } }
    /// Never ask the server to convert: play files as they are, or say why not.
    public var disableTranscoding: Bool { didSet { save(disableTranscoding, "playback.disableTranscoding") } }
    /// The phone remote: the TV answers iPhones and iPads; a phone or iPad
    /// looks for TVs. Off on either, they don't connect.
    public var allowRemote: Bool { didSet { save(allowRemote, "companion.allowRemote") } }
    /// How long things stay in Continue Watching after they were last played.
    public var continueWatchingWindow: ContinueWatchingWindow { didSet { save(continueWatchingWindow.rawValue, "browse.continueWatching") } }
    /// Libraries left out of the app (Settings → Libraries), by id.
    public var hiddenLibraries: Set<String> { didSet { save(Array(hiddenLibraries), "browse.hiddenLibraries") } }
    /// iPhone/iPad: downloads may use cellular data (off: Wi-Fi only).
    public var downloadsOverCellular: Bool { didSet { save(downloadsOverCellular, "downloads.cellular") } }
    /// What Download does without asking ("original", "high", "medium", "small").
    public var downloadQuality: String { didSet { save(downloadQuality, "downloads.quality") } }

    public init(defaults: UserDefaults = .standard, accountId: String? = nil) {
        self.defaults = defaults
        self.accountId = accountId
        let k: (String) -> String = { Self.storageKey(for: $0, accountId: accountId) }
        enginePreference = EnginePreference(rawValue: defaults.string(forKey: "playback.engine") ?? "") ?? .automatic
        maxBitrate = defaults.object(forKey: "playback.maxBitrate") as? Int
        downloadsOverCellular = defaults.object(forKey: "downloads.cellular") as? Bool ?? false
        downloadQuality = defaults.string(forKey: "downloads.quality") ?? "original"
        matchContent = defaults.object(forKey: "playback.matchContent") as? Bool ?? true
        speakersButton = defaults.bool(forKey: "player.speakersButton")          // off unless chosen (a launch argument reads too)
        preferPassthrough = defaults.object(forKey: "playback.passthrough") as? Bool ?? true
        subtitleMode = SubtitleMode(rawValue: defaults.string(forKey: k("subtitles.mode")) ?? "") ?? .always
        subtitleScale = defaults.object(forKey: k("subtitles.scale")) as? Double ?? 1.0
        subtitleStyle = SubtitleStyle(rawValue: defaults.string(forKey: k("subtitles.style")) ?? "") ?? .classic
        subtitleFont = SubtitleFont(rawValue: defaults.string(forKey: k("subtitles.font")) ?? "") ?? .system
        audiobookRate = defaults.object(forKey: k("audiobooks.rate")) as? Double ?? 1.0
        smartSpeed = defaults.object(forKey: k("audiobooks.smartSpeed")) as? Bool ?? false
        autoplayNextEpisode = defaults.object(forKey: k("playback.autoplayNext")) as? Bool ?? true
        skipIntrosAutomatically = defaults.object(forKey: k("playback.autoSkipIntro")) as? Bool ?? false
        showPerformanceHUD = defaults.object(forKey: "debug.perfHUD") as? Bool ?? false
        themeId = defaults.string(forKey: k("appearance.theme")) ?? Self.defaultTheme
        customAccentIndex = defaults.object(forKey: k("appearance.accent")) as? Int
        playThemeMusic = defaults.object(forKey: k("detail.themeMusic")) as? Bool ?? true
        themeMusicForMovies = defaults.object(forKey: k("detail.themeMusicMovies")) as? Bool ?? false
        onlineThemeFallback = defaults.object(forKey: k("detail.themeMusicOnline")) as? Bool ?? true
        hideSpoilers = defaults.object(forKey: k("browse.hideSpoilers")) as? Bool ?? true
        hiddenLibraries = Set(defaults.stringArray(forKey: k("browse.hiddenLibraries")) ?? [])
        continueWatchingWindow = ContinueWatchingWindow(rawValue: defaults.string(forKey: k("browse.continueWatching")) ?? "") ?? .week
        disableTranscoding = defaults.object(forKey: k("playback.disableTranscoding")) as? Bool ?? false
        allowRemote = defaults.object(forKey: "companion.allowRemote") as? Bool ?? true
    }

    /// Bumper Dark, until someone picks another theme.
    public static let defaultTheme = "bumper"

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: Self.storageKey(for: key, accountId: accountId))
        if !applyingRemote { sync?.push(value, forKey: key) }
    }

    private func saveOptional(_ value: Any?, _ key: String) {
        let target = Self.storageKey(for: key, accountId: accountId)
        if let value { defaults.set(value, forKey: target) } else { defaults.removeObject(forKey: target) }
        if !applyingRemote { sync?.push(value, forKey: key) }
    }

    /// Switches user-scoped preferences to `accountId` (nil when signed out),
    /// migrating legacy unscoped preferences once for the first account so
    /// existing installs keep their settings while additional accounts start
    /// clean and isolated.
    public func attach(account accountId: String?) {
        if let accountId, !defaults.bool(forKey: "account.settings.migrated") {
            let args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            for key in Self.userScopedKeys where args[key] == nil {
                let scoped = Self.storageKey(for: key, accountId: accountId)
                if defaults.object(forKey: scoped) == nil, let existing = defaults.object(forKey: key) {
                    defaults.set(existing, forKey: scoped)
                }
            }
            defaults.set(true, forKey: "account.settings.migrated")
        }
        self.accountId = accountId
        reloadSynced()
    }

    /// Another device changed something, or the active account changed: reload
    /// all user-scoped preferences (only what differs is set, so nothing
    /// re-renders for no reason).
    public func reloadSynced() {
        applyingRemote = true
        defer { applyingRemote = false }
        let k: (String) -> String = { Self.storageKey(for: $0, accountId: self.accountId) }
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<AppSettings, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }
        set(\.subtitleMode, SubtitleMode(rawValue: defaults.string(forKey: k("subtitles.mode")) ?? "") ?? .always)
        set(\.subtitleScale, defaults.object(forKey: k("subtitles.scale")) as? Double ?? 1.0)
        set(\.subtitleStyle, SubtitleStyle(rawValue: defaults.string(forKey: k("subtitles.style")) ?? "") ?? .classic)
        set(\.subtitleFont, SubtitleFont(rawValue: defaults.string(forKey: k("subtitles.font")) ?? "") ?? .system)
        set(\.audiobookRate, defaults.object(forKey: k("audiobooks.rate")) as? Double ?? 1.0)
        set(\.smartSpeed, defaults.object(forKey: k("audiobooks.smartSpeed")) as? Bool ?? false)
        set(\.autoplayNextEpisode, defaults.object(forKey: k("playback.autoplayNext")) as? Bool ?? true)
        set(\.skipIntrosAutomatically, defaults.object(forKey: k("playback.autoSkipIntro")) as? Bool ?? false)
        set(\.themeId, defaults.string(forKey: k("appearance.theme")) ?? Self.defaultTheme)
        set(\.customAccentIndex, defaults.object(forKey: k("appearance.accent")) as? Int)
        set(\.playThemeMusic, defaults.object(forKey: k("detail.themeMusic")) as? Bool ?? true)
        set(\.themeMusicForMovies, defaults.object(forKey: k("detail.themeMusicMovies")) as? Bool ?? false)
        set(\.onlineThemeFallback, defaults.object(forKey: k("detail.themeMusicOnline")) as? Bool ?? true)
        set(\.hideSpoilers, defaults.object(forKey: k("browse.hideSpoilers")) as? Bool ?? true)
        set(\.hiddenLibraries, Set(defaults.stringArray(forKey: k("browse.hiddenLibraries")) ?? []))
        set(\.continueWatchingWindow, ContinueWatchingWindow(rawValue: defaults.string(forKey: k("browse.continueWatching")) ?? "") ?? .week)
        set(\.disableTranscoding, defaults.object(forKey: k("playback.disableTranscoding")) as? Bool ?? false)
    }
}

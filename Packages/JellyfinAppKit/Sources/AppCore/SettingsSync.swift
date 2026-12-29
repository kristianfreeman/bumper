public import Foundation

/// Your preferences on every device on the same iCloud account — both Apple
/// TVs, the iPhone, the iPad, the Mac (one app ID, one iCloud key-value
/// store). Only what's yours syncs (subtitles, what plays next, spoilers,
/// the theme, hidden libraries); what belongs to a device stays on it (its
/// player, bitrate, frame-rate matching, receiver, remote, downloads).
///
/// iCloud wins at launch (another device changed it last), so a new TV
/// starts as you've set things up; a change anywhere arrives everywhere.
@MainActor
public final class SettingsSync {
    public static let keys: Set<String> = [
        "subtitles.mode", "subtitles.scale", "subtitles.style", "subtitles.font",
        "playback.autoplayNext", "playback.autoSkipIntro", "playback.disableTranscoding",
        "browse.hideSpoilers", "browse.hiddenLibraries", "browse.continueWatching",
        "detail.themeMusic", "detail.themeMusicMovies", "detail.themeMusicOnline",
        "appearance.theme", "appearance.accent",
        "audiobooks.rate", "audiobooks.smartSpeed",
    ]

    private let store: NSUbiquitousKeyValueStore
    private let defaults: UserDefaults
    public private(set) var accountId: String?
    private var observer: (any NSObjectProtocol)?
    /// Called (on the main actor) after another device's change lands in `defaults`.
    public var onChange: (() -> Void)?

    public init(defaults: UserDefaults, store: NSUbiquitousKeyValueStore = .default, accountId: String? = nil) {
        self.defaults = defaults
        self.store = store
        self.accountId = accountId
    }

    public func attach(account accountId: String?) {
        self.accountId = accountId
    }

    private func cloudKey(for key: String) -> String {
        accountId.map { "\($0).\(key)" } ?? key
    }

    private func localKey(for key: String) -> String {
        AppSettings.storageKey(for: key, accountId: accountId)
    }

    /// Before the settings are read: iCloud's values into this device's.
    public func pull() {
        store.synchronize()
        let allowLegacy = accountId == nil || !defaults.bool(forKey: "cloud.settings.legacyClaimed")
        var claimedLegacy = false
        for key in Self.keys {
            let scoped = cloudKey(for: key)
            if let value = store.object(forKey: scoped) {
                defaults.set(value, forKey: localKey(for: key))
            } else if allowLegacy, accountId != nil, let legacy = store.object(forKey: key) {
                defaults.set(legacy, forKey: localKey(for: key))
                store.set(legacy, forKey: scoped)
                claimedLegacy = true
            }
        }
        if claimedLegacy { defaults.set(true, forKey: "cloud.settings.legacyClaimed") }
    }

    /// The first device to sync gives iCloud what it has (set before syncing
    /// existed), so the others start from it — what's saved, never a launch
    /// argument: `-subtitles.mode off` for one diagnostic run on a Mac
    /// became iCloud's value, and both Apple TVs turned subtitles off.
    public func seed(arguments: [String: Any] = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)) {
        for key in Self.keys where store.object(forKey: cloudKey(for: key)) == nil && arguments[key] == nil {
            if let value = defaults.object(forKey: localKey(for: key)) {
                store.set(value, forKey: cloudKey(for: key))
            }
        }
    }

    public func push(_ value: Any?, forKey key: String) {
        guard Self.keys.contains(key) else { return }
        store.set(value, forKey: cloudKey(for: key))
    }

    /// Another device's changes, as they arrive.
    public func start() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                          object: store, queue: .main) { [weak self] note in
            let changed = Set(note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? [])
            MainActor.assumeIsolated {
                guard let self else { return }
                var any = false
                for key in Self.keys {
                    let scoped = self.cloudKey(for: key)
                    guard changed.contains(scoped) else { continue }
                    let target = self.localKey(for: key)
                    if let value = self.store.object(forKey: scoped) {
                        self.defaults.set(value, forKey: target)
                    } else {
                        self.defaults.removeObject(forKey: target)
                    }
                    any = true
                }
                if any { self.onChange?() }
            }
        }
        store.synchronize()
    }
}

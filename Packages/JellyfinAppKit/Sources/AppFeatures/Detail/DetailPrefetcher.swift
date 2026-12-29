import AppCore
import DesignSystem
import Foundation
import Instrumentation
import JellyfinAPI

/// Fetches a title's full details (and big artwork) while its card is merely
/// *focused*, so opening it is instant. Results also go to the persistent
/// ContentCache, so re-visits paint immediately even across launches
/// (stale-while-revalidate; the detail page still refreshes in background).
@MainActor
final class DetailPrefetcher {
    static let shared = DetailPrefetcher()

    private var inflight: [String: Task<Void, Never>] = [:]
    private var ready: [String: (item: BaseItem, at: ContinuousClock.Instant)] = [:]
    private static let freshness: Duration = .seconds(90)

    static func cacheKey(_ id: String) -> String { "detail-\(id)" }

    /// Full item if we fetched it recently.
    func freshItem(_ id: String) -> BaseItem? {
        guard let entry = ready[id], entry.at.duration(to: .now) < Self.freshness else { return nil }
        return entry.item
    }

    /// Exact image requests the detail page's `FocusBackdrop` and `TitleArt`
    /// will ask for, so prefetches hit memory and disk caches instead of
    /// downloading an oversized duplicate.
    static func imageRequests(for item: BaseItem, client: JellyfinClient, displayScale: CGFloat = 2) -> [ImageRequest] {
        var requests: [ImageRequest] = []
        if let backdrop = ArtworkSource.resolve(item, .backdrop)?.request(client: client, pixelWidth: 1920) {
            requests.append(backdrop)
        }
        if item.kind != .episode {
            let baseLogoWidth: CGFloat = item.kind == .series ? 440 : 640
            let logoPoints = (baseLogoWidth * Layout.pick(tv: 1, mac: 0.7, pad: 0.75, phone: 0.55)).rounded()
            if let logo = ArtworkSource.resolve(item, .logo)?.request(client: client, pixelWidth: Int(logoPoints * displayScale)) {
                requests.append(logo)
            }
        }
        return requests
    }

    func prefetch(_ item: BaseItem, client: JellyfinClient, displayScale: CGFloat = 2) {
        let id = item.id
        guard freshItem(id) == nil, inflight[id] == nil else { return }
        ImagePipeline.shared.prefetch(Self.imageRequests(for: item, client: client, displayScale: displayScale))
        inflight[id] = Task { [weak self] in
            defer { self?.inflight[id] = nil }
            guard let full = await MetadataTraffic.asBackground({ try? await client.item(id: id) }) else { return }
            self?.store(full)
        }
    }

    func store(_ item: BaseItem) {
        ready[item.id] = (item, .now)
        if ready.count > 200 { ready = ready.filter { $0.value.at.duration(to: .now) < Self.freshness } }
        Task { await ContentCache.shared.store(item, for: Self.cacheKey(item.id)) }
    }

    func clear() {
        for task in inflight.values { task.cancel() }
        inflight.removeAll()
        ready.removeAll()
    }
}

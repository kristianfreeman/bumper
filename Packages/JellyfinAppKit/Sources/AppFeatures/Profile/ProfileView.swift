import AppCore
import DesignSystem
import Foundation
import JellyfinAPI
import Observation
import SwiftUI

// MARK: - Stats

nonisolated struct UserStats: Codable, Sendable {
    var moviesWatched = 0
    var episodesWatched = 0
    var showsStarted = 0
    var favorites = 0
    var inProgress = 0
    var hoursWatched = 0.0
    var topGenres: [GenreCount] = []

    struct GenreCount: Codable, Sendable, Hashable { var name: String; var count: Int }
}

@MainActor
@Observable
final class ProfileModel {
    private(set) var user: UserDto?
    private(set) var stats: UserStats?
    private(set) var server: PublicSystemInfo?

    func load(client: JellyfinClient) async {
        let key = "profile-stats-\(client.userId ?? "")"
        if stats == nil { stats = await ContentCache.shared.value(UserStats.self, for: key) }   // instant repaint
        async let user = try? client.currentUser()
        async let server = try? client.publicSystemInfo()
        async let fresh = Self.computeStats(client: client)
        self.user = await user
        self.server = await server
        let computed = await fresh
        stats = computed
        await ContentCache.shared.store(computed, for: key)
    }

    /// Counts are `limit=0` queries (the server counts, nothing is sent);
    /// hours and genres need the played items themselves, asked for with
    /// no images and only the fields used.
    nonisolated static func computeStats(client: JellyfinClient) async -> UserStats {
        await MetadataTraffic.asBackground {
            func query(_ types: [ItemKind], _ filters: [String], limit: Int?, fields: [ItemField] = [], count: Bool = false) -> ItemQuery {
                var q = ItemQuery(includeItemTypes: types, sortBy: [], limit: limit)
                q.filters = filters
                q.fields = fields
                q.imageTypes = []
                q.enableTotalRecordCount = count
                return q
            }
            async let movies = try? client.items(query([.movie], ["IsPlayed"], limit: 10_000, fields: [.genres]))
            async let episodes = try? client.items(query([.episode], ["IsPlayed"], limit: 50_000))
            async let favorites = try? client.items(query([.movie, .series, .episode], ["IsFavorite"], limit: 0, count: true))
            async let resumable = try? client.items(query([.movie, .episode], ["IsResumable"], limit: 0, count: true))
            async let series = try? client.items(query([.series], [], limit: 10_000, fields: [.genres]))

            let playedMovies = await movies?.items ?? []
            let playedEpisodes = await episodes?.items ?? []
            let started = Set(playedEpisodes.compactMap(\.seriesId))
            let startedSeries = (await series?.items ?? []).filter { started.contains($0.id) }

            var genres: [String: Int] = [:]
            for item in playedMovies + startedSeries { for g in item.genres ?? [] { genres[g, default: 0] += 1 } }
            let ticks = (playedMovies + playedEpisodes).reduce(Int64(0)) { $0 + ($1.runTimeTicks ?? 0) }

            return UserStats(
                moviesWatched: playedMovies.count,
                episodesWatched: playedEpisodes.count,
                showsStarted: started.count,
                favorites: await favorites?.totalRecordCount ?? 0,
                inProgress: await resumable?.totalRecordCount ?? 0,
                hoursWatched: Double(ticks) / Double(BaseItem.ticksPerSecond) / 3600,
                topGenres: genres.sorted { $0.value > $1.value }.prefix(6).map { .init(name: $0.key, count: $0.value) }
            )
        }
    }
}

// MARK: - Page

struct ProfileView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.pageWidth) private var width
    @State private var model = ProfileModel()

    var body: some View {
        Page(nil) {
            identity
            TileGrid(.small) { statTiles }
            genres
            details
        }
        .task {
            guard let client = app.session?.client else { return }
            await model.load(client: client)
        }
    }

    /// Who: the picture, the name, what they are; beside each other on a
    /// wide page, stacked on a phone.
    private var identity: some View {
        let wide = width >= MastheadMetrics.wideFrom
        let layout = wide ? AnyLayout(HStackLayout(spacing: MastheadMetrics.gap)) : AnyLayout(VStackLayout(spacing: MastheadMetrics.lineGap))
        return layout {
            UserAvatar(size: PanelMetrics.avatar)
            VStack(alignment: wide ? .leading : .center, spacing: MastheadMetrics.lineGap) {
                Text(model.user?.name ?? app.session?.account.userName ?? "")
                    .font(.pageTitleSmall)
                    .tracking(BumperFonts.Tracking.pageTitleSmall)
                    .foregroundStyle(theme.primaryText)
                if model.user?.policy?.isAdministrator == true {
                    Text("Administrator").font(.labelText.weight(.semibold))
                        .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
                        .background(theme.accent.opacity(Dim.trace), in: .capsule)
                        .foregroundStyle(theme.accent)
                }
                if let active = model.user?.lastActivityDate {
                    Text("Last active \(active.formatted(.relative(presentation: .named)))")
                        .font(.detailText).foregroundStyle(theme.secondaryText)
                }
                if app.accounts.accounts.count > 1 {
                    Pill("Switch User", systemImage: "person.2", alwaysShowsTitle: true) { app.switchToNextAccount() }
                        .accessibilityIdentifier("profile.switch")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
    }

    @ViewBuilder private var statTiles: some View {
        let s = model.stats
        StatTile(symbol: "film", value: s.map { "\($0.moviesWatched)" }, label: "Movies watched")
        StatTile(symbol: "tv", value: s.map { "\($0.episodesWatched)" }, label: "Episodes watched")
        StatTile(symbol: "clock", value: s.map { Self.hours($0.hoursWatched) }, label: "Watched")
        StatTile(symbol: "rectangle.stack", value: s.map { "\($0.showsStarted)" }, label: "Shows started")
        StatTile(symbol: "play.circle", value: s.map { "\($0.inProgress)" }, label: "In progress")
        StatTile(symbol: "heart", value: s.map { "\($0.favorites)" }, label: "Favorites")
    }

    static func hours(_ h: Double) -> String {
        h >= 48 ? "\(Int((h / 24).rounded())) days" : "\(Int(h.rounded())) hours"
    }

    @ViewBuilder
    private var genres: some View {
        if let top = model.stats?.topGenres, let most = top.first?.count, most > 0 {
            Panel {
                VStack(alignment: .leading, spacing: MastheadMetrics.lineGap * 2) {
                    Text("Favourite Genres").font(.sectionTitle).foregroundStyle(theme.primaryText)
                    ForEach(top, id: \.self) { g in
                        HStack(spacing: MastheadMetrics.lineGap * 2) {
                            Text(g.name).font(.detailText).foregroundStyle(theme.primaryText).lineLimit(1)
                                .frame(width: PanelMetrics.label, alignment: .leading)
                            Meter(Double(g.count) / Double(most))
                            Text("\(g.count)").font(.detailText.monospacedDigit()).foregroundStyle(theme.secondaryText)
                                .frame(width: PanelMetrics.count, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var details: some View {
        Panel {
            VStack(alignment: .leading, spacing: MastheadMetrics.lineGap * 2) {
                Text("Server & Device").font(.sectionTitle).foregroundStyle(theme.primaryText)
                Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 12) {
                    if let session = app.session {
                        row("Server", model.server?.serverName ?? session.server.name)
                        row("Jellyfin", model.server?.version ?? session.server.version ?? "–")
                        row("Address", session.server.url.host() ?? session.server.url.absoluteString)
                    }
                    row(Platform.isTV ? "Apple TV" : DownloadWords.device, PerfRecorder.hardwareModel)
                    row("App", "\(Brand.displayName) \(Brand.version) (\(Brand.build))")
                }
                .font(.detailText)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(theme.secondaryText)
            Text(value).foregroundStyle(theme.primaryText)
        }
    }
}

struct StatTile: View {
    let symbol: String
    let value: String?
    let label: String
    @Environment(\.theme) private var theme

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: MastheadMetrics.lineGap) {
                Image(systemName: symbol).font(.symbol).foregroundStyle(theme.accent)
                Text(value ?? "–").font(.statValue).foregroundStyle(theme.primaryText)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text(label).font(.detailText).foregroundStyle(theme.secondaryText).lineLimit(1)
            }
        }
    }
}

/// The signed-in user's Jellyfin picture, or their monogram.
struct UserAvatar: View {
    let size: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let account = app.session?.account
        ZStack {
            Monogram(account?.userName ?? "?", size: size)
            if let account, let tag = account.imageTag, let client = app.session?.client {
                RemoteImage(request: ImageRequest(url: client.userImageURL(userId: account.userId, tag: tag, size: Int(size * scale)), maxPixelSize: Int(size * scale)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }

}

/// Minimal async image through the shared pipeline (memory/disk cached).
struct RemoteImage: View {
    let request: ImageRequest
    @State private var image: CGImage?

    var body: some View {
        // A real base view: modifiers on an empty Group never run, so the
        // load task never started.
        Color.clear
            .overlay {
                if let image = image ?? ImagePipeline.shared.cachedImage(for: request) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .task(id: request) {
            if ImagePipeline.shared.cachedImage(for: request) == nil {
                image = try? await ImagePipeline.shared.image(for: request)
            }
        }
    }
}

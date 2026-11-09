public import JellyfinAPI
import Foundation
public import SwiftUI

/// Made-up items for stories: names, years and blurhashes (colour without a
/// server, drawn at once, so the gallery's pictures need no network).
public enum KitSamples {
    static let hashes = [
        "LEHV6nWB2yk8pyo0adR*.7kCMdnj", "LGF5]+Yk^6#M@-5c,1J5@[or[Q6.", "L6PZfSi_.AyE_3t7t7R**0o#DgR4",
        "LKO2?U%2Tw=w]~RBVZRi};RPxuwH", "L5H2EC=PM+yV0g-mq.wG9c010J}I", "L9AB*A%LPqys8_H=yDR5nMMeVXR5",
    ]

    static func item(_ id: String, _ name: String, _ kind: ItemKind, hash: Int, year: Int? = nil, minutes: Int? = nil,
                     progress: Double? = nil, played: Bool = false) -> BaseItem {
        var item = BaseItem(id: "kit-\(id)", name: name, kind: kind)
        let h = hashes[hash % hashes.count]
        item.imageTags = ["Primary": "kit", "Thumb": "kit"]
        item.backdropImageTags = ["kit"]
        item.imageBlurHashes = ["Primary": ["kit": h], "Thumb": ["kit": h], "Backdrop": ["kit": h]]
        item.productionYear = year
        if let minutes { item.runTimeTicks = Int64(minutes) * 60 * BaseItem.ticksPerSecond }
        if progress != nil || played {
            var data = UserItemData()
            data.playedPercentage = progress.map { $0 * 100 }
            data.played = played
            item.userData = data
        }
        return item
    }

    public static let movie = item("movie", "The Long Harbour", .movie, hash: 0, year: 2019, minutes: 112)
    public static let movies: [BaseItem] = [
        movie,
        item("m2", "Northern Lights Hotel", .movie, hash: 1, year: 2022, minutes: 98),
        item("m3", "A Quiet Engine", .movie, hash: 2, year: 2017, minutes: 124),
        item("m4", "Paper Satellites", .movie, hash: 3, year: 2024, minutes: 105),
        item("m5", "Saltwater", .movie, hash: 4, year: 2015, minutes: 131),
        item("m6", "The Glass Orchard", .movie, hash: 5, year: 2021, minutes: 89),
    ]

    public static func movie(progress: Double?, played: Bool) -> BaseItem {
        item("movie", "The Long Harbour", .movie, hash: 0, year: 2019, minutes: 112, progress: progress, played: played)
    }

    public static func episode(progress: Double? = nil) -> BaseItem {
        var e = item("ep", "The Lighthouse Keeper", .episode, hash: 3, minutes: 47, progress: progress)
        e.seriesName = "Coastline"
        e.parentIndexNumber = 2
        e.indexNumber = 5
        return e
    }

    public static func album(name: String = "Continuous", artist: String? = "The Test Pattern", progress: Double? = nil) -> BaseItem {
        var a = item("album", name, .musicAlbum, hash: 4, year: 2024, progress: progress)
        a.albumArtist = artist
        return a
    }

    public static let person = Person(id: "kit-person", name: "Samantha Reyes", role: "Captain Ada Moore", type: "Actor")

    /// A dark, blurred picture standing in for playing video behind a panel.
    @MainActor public static var videoStill: some View {
        Artwork(item: movie, kind: .backdrop, width: 640).overlay(VideoInk.scrim)
    }

    public static let longName = "The Extraordinarily Long Title of a Film That Will Not Fit"
}

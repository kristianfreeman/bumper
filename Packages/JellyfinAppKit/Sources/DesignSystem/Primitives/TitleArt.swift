public import JellyfinAPI
public import SwiftUI

/// The title as the show's logo where there is one, else in type — sized
/// to the page: never wider than it, so nothing lays out past the screen's
/// edge while the image arrives.
public struct TitleArt: View {
    let item: BaseItem
    /// A series page's: smaller, above the episode it describes.
    let small: Bool

    public init(item: BaseItem, small: Bool) { self.item = item; self.small = small }
    @Environment(\.pageWidth) private var pageWidth
    @Environment(\.theme) private var theme

    private var box: CGSize {
        let tv = small ? CGSize(width: 440, height: 130) : CGSize(width: 640, height: 200)
        let scale = Layout.pick(tv: 1, mac: 0.7, pad: 0.75, phone: 0.55)
        let width = min((tv.width * scale).rounded(), (pageWidth * 0.8).rounded())
        return CGSize(width: width, height: (tv.height * scale).rounded())
    }

    private var fontSize: CGFloat {
        let tv: CGFloat = small ? 52 : 72
        return Layout.pick(tv: tv, mac: tv * 0.62, pad: tv * 0.66, phone: small ? 24 : 30)
    }

    public var body: some View {
        if ArtworkSource.resolve(item, .logo) != nil && item.kind != .episode {
            Artwork(item: item, kind: .logo, width: box.width, contentMode: .fit)
                .frame(width: box.width, height: box.height, alignment: .bottomLeading)
        } else {
            Text(item.name ?? "")
                .font(BumperFonts.display(size: fontSize, weight: small ? .extrabold : .black))
                .tracking(BumperFonts.Tracking.titleArt(fontSize: fontSize))
                .foregroundStyle(theme.primaryText)
                .lineLimit(small ? 1 : 2)
                .minimumScaleFactor(0.8)
        }
    }
}

@testable import AppCore
import Foundation
import Testing

/// A downloaded album's cover is kept once and found at any size.
struct KeptImageTests {
    @Test func theSamePictureAtAnySizeIsOneKeptFile() {
        let small = URL(string: "http://s/Items/a1/Images/Primary?tag=t1&maxWidth=256&quality=90&api_key=x")!
        let large = URL(string: "http://s/Items/a1/Images/Primary?maxWidth=1024&tag=t1")!
        let newer = URL(string: "http://s/Items/a1/Images/Primary?maxWidth=1024&tag=t2")!
        let other = URL(string: "http://s/Items/a2/Images/Primary?tag=t1")!
        #expect(ImagePipeline.keptName(small) == ImagePipeline.keptName(large))
        #expect(ImagePipeline.keptName(large) != ImagePipeline.keptName(newer))
        #expect(ImagePipeline.keptName(large) != ImagePipeline.keptName(other))
    }
}

import Testing
@testable import AmgiAppShared

@Suite("Retrieval: a note's images")
struct RetrievalImageTextTests {
    @MainActor @Test("every <img src> maps to its media segment, once, local files only")
    func imageSegmentIDs() {
        let fields = #"Front<br><img src="pharm_topic_051_v3.png">\#u{1f}<IMG class=x src='a%20b.png'><img src="https://x.com/r.png"><img src="pharm_topic_051_v3.png"><img src=c&amp;d.jpg>"#
        #expect(CollectionRetrievalCoordinator.imageSegmentIDs(in: fields) == [
            "media:pharm_topic_051_v3.png:image", "media:a b.png:image", "media:c&d.jpg:image",
        ])
        #expect(CollectionRetrievalCoordinator.imageSegmentIDs(in: "no pictures") == [])
    }
}

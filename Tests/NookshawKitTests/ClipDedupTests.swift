import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipDedupTests {
    @Test func helloWorldHelloMovesExistingPinnedItemToTop() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let hello = try #require(try store.insert(text: "hello", sourceName: "Old source"))
        try store.pin(id: hello.id)
        context.advance(seconds: 1)
        try store.insert(text: "world")
        context.advance(seconds: 1)
        let duplicate = try #require(try store.insert(text: "hello", sourceBundleID: "new.app", sourceName: "New source"))
        #expect(try store.count() == 2)
        #expect(try store.list().map(\.text) == ["hello", "world"])
        #expect(duplicate.id == hello.id)
        #expect(duplicate.pinned)
        #expect(duplicate.copyCount == 2)
        #expect(duplicate.firstCopied == hello.firstCopied)
        #expect(duplicate.lastCopied == context.now)
        #expect(duplicate.sourceName == "New source")
        #expect(try store.keywordSearch("Old source").isEmpty)
        #expect(try store.keywordSearch("New source").map(\.id) == [hello.id])
    }

    @Test func filesHashSortedPathsAndKindsDoNotCollide() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        let first = try #require(try store.insert(files: [a, b]))
        #expect(try store.insert(files: [b, a])?.id == first.id)
        let url = URL(string: "https://example.com")!
        let text = try #require(try store.insert(text: url.absoluteString))
        let link = try #require(try store.insert(url: url))
        #expect(text.hash != link.hash)
        #expect(try store.insert(text: "é")?.hash != store.insert(text: "e\u{301}")?.hash)
        #expect(try store.insert(text: "hello")?.hash != store.insert(text: "hello ")?.hash)
    }

    @Test func imageDuplicateKeepsAssetsOCRAndVectors() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let first = try #require(try store.insert(image: clipImage()))
        try store.setOCRText(id: first.id, text: "invoice")
        try store.setVector(id: first.id, vector: FakeEmbedder.vector(for: "invoice"))
        try store.pin(id: first.id)
        context.advance(seconds: 1)
        let duplicate = try #require(try store.insert(image: clipImage(thumbnail: "different thumb")))
        #expect(duplicate.id == first.id)
        #expect(duplicate.imagePath == first.imagePath)
        #expect(duplicate.pinned)
        #expect(duplicate.embedState == .done)
        #expect(duplicate.ocrText == "invoice")
        #expect(try Data(contentsOf: URL(fileURLWithPath: try #require(duplicate.thumbnailPath))) == Data("thumb".utf8))
        #expect(try store.pendingWorkCount() == 0)
        try store.bump(id: first.id)
        #expect(try store.item(id: first.id)?.copyCount == 3)
        #expect(try store.count() == 1)
    }

    /// Nookshaw's own copy-back moves the item up without making Nookshaw its source (review m1).
    @Test func copyBackKeepsTheSourceApp() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let mail = try #require(try store.insert(text: "invoice 1042", sourceBundleID: "com.apple.mail", sourceName: "Mail"))
        try store.insert(text: "something newer")
        context.advance(seconds: 1)
        try store.bump(id: mail.id)
        let bumped = try #require(try store.item(id: mail.id))
        #expect(bumped.sourceBundleID == "com.apple.mail" && bumped.sourceName == "Mail")
        #expect(bumped.copyCount == 2 && bumped.lastCopied == context.now)
        #expect(try store.list().first?.id == mail.id)
        #expect(try store.keywordSearch("Mail").map(\.id) == [mail.id])
    }
}

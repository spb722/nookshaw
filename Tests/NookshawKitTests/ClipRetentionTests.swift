import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipRetentionTests {
    @Test(arguments: [ClipRetention.oneDay, .sevenDays, .thirtyDays, .ninetyDays])
    func eachChoiceExpiresOnlyStrictlyOlderUnpinnedItems(_ retention: ClipRetention) throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let expired = try #require(try store.insert(image: clipImage("old")))
        let pinned = try #require(try store.insert(image: clipImage("pinned")))
        try store.pin(id: pinned.id)
        context.advance(seconds: 1)
        let boundary = try #require(try store.insert(text: "at cutoff"))
        context.advance(days: Double(retention.rawValue))
        #expect(try store.cleanup(retention: retention) == 1)
        #expect(try store.item(id: expired.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: try #require(expired.imagePath)))
        #expect(try store.item(id: pinned.id)?.pinned == true)
        #expect(FileManager.default.fileExists(atPath: try #require(pinned.imagePath)))
        #expect(try store.item(id: boundary.id) != nil)
    }

    @Test func defaultIsSevenDaysAndForeverDoesNotExpire() throws {
        #expect(ClipRetention.default == .sevenDays)
        let context = try ClipTestContext()
        let store = try context.store()
        try store.insert(text: "old")
        context.advance(days: 8)
        #expect(try store.cleanup(retention: .forever) == 0)
        #expect(try store.count() == 1)
        #expect(try store.cleanup() == 1)
    }

    @Test func lastCopyRestartsRetentionAndShorteningAppliesImmediately() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let again = try #require(try store.insert(text: "copied again"))
        let old = try #require(try store.insert(text: "old"))
        context.advance(days: 8)
        try store.insert(text: "copied again")
        #expect(try store.cleanup(retention: .thirtyDays) == 0)
        #expect(try store.cleanup(retention: .oneDay) == 1)
        #expect(try store.item(id: old.id) == nil)
        #expect(try store.item(id: again.id) != nil)
    }

    @Test func clearKeepsPinnedUnlessRequestedAndCascadesSearchData() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let pinned = try #require(try store.insert(image: clipImage("pinned image")))
        try store.pin(id: pinned.id)
        let other = try #require(try store.insert(image: clipImage("other image")))
        try store.setOCRText(id: other.id, text: "invoice")
        try store.setVector(id: other.id, vector: FakeEmbedder.vector(for: "invoice"))
        #expect(try store.clearHistory() == 1)
        #expect(try store.item(id: pinned.id) != nil)
        #expect(try store.keywordSearch("invoice").isEmpty)
        #expect(try store.cosineSearch(vector: FakeEmbedder.vector(for: "invoice")).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try #require(other.imagePath)))
        #expect(try store.clearHistory(includePinned: true) == 1)
        #expect(try store.count() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("images").path).isEmpty)
    }
}

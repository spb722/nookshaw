import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipSearchMergeTests {
    @Test func keywordFirstThenCloseMeaningMatchesWithoutDuplicates() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let invoice = try #require(try store.insert(text: "invoice 12"))
        let bill = try #require(try store.insert(text: "the bill must be paid by Friday"))
        let weak = try #require(try store.insert(text: "lunch"))
        let merged = ClipSearchMerge.merge(keyword: [invoice], meaning: [
            ClipSearchResult(clip: bill, score: 0.8),
            ClipSearchResult(clip: invoice, score: 0.75),
            ClipSearchResult(clip: weak, score: 0.5),
        ])
        #expect(merged.map(\.id) == [invoice.id, bill.id])
    }

    @Test func noMeaningMatchAboveTheFloorAddsNothing() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let item = try #require(try store.insert(text: "lunch"))
        #expect(ClipSearchMerge.merge(keyword: [], meaning: [ClipSearchResult(clip: item, score: 0.1)]).isEmpty)
        #expect(ClipSearchMerge.merge(keyword: [item], meaning: []).map(\.id) == [item.id])
    }

    @Test func meaningSearchFindsAVectorOnlyItem() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let bill = try #require(try store.insert(text: "the bill must be paid by Friday"))
        var vector = [Float](repeating: 0, count: ClipStore.vectorDimension)
        vector[3] = 1
        try store.setVector(id: bill.id, vector: vector)
        #expect(try store.keywordSearch("payment due").isEmpty)
        let merged = ClipSearchMerge.merge(keyword: try store.keywordSearch("payment due"),
                                           meaning: try store.cosineSearch(vector: vector))
        #expect(merged.map(\.id) == [bill.id])
    }

    @Test func ocrSkipsWhatItCannotRead() throws {
        let context = try ClipTestContext()
        let file = context.folder.appendingPathComponent("not-an-image.png")
        try Data("nope".utf8).write(to: file)
        let result = ClipOCR.read(file)
        #expect(result.text == nil)
        #expect(result.skipped != nil)
    }
}

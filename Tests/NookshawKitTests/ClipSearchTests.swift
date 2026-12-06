import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipSearchTests {
    @Test func keywordsFindEverySearchableFieldWithoutAModel() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let text = try #require(try store.insert(text: "invoice due Friday"))
        let link = try #require(try store.insert(url: URL(string: "https://example.com/invoice")!))
        let file = try #require(try store.insert(files: [URL(fileURLWithPath: "/private/path/invoice.pdf")]))
        let source = try #require(try store.insert(text: "unrelated", sourceName: "Invoice Editor"))
        let image = try #require(try store.insert(image: clipImage()))
        try store.setOCRText(id: image.id, text: "invoice 502")
        try store.insert(text: "unrelated item")
        #expect(Set(try store.keywordSearch("invoi").map(\.id)) == Set([text.id, link.id, file.id, source.id, image.id]))
        #expect(try store.keywordSearch("Friday").map(\.id) == [text.id])
        #expect(try store.keywordSearch("502").map(\.id) == [image.id])
        #expect(try store.keywordSearch("private").isEmpty) // file names, not the user's parent directory
        #expect(try store.keywordSearch("invoice", limit: 2).count == 2)
        #expect(try store.keywordSearch("invoice", limit: 0).isEmpty)
        #expect(try store.keywordSearch("").count == 6)
    }

    @Test func shortQueriesUseLiteralSubstringAndFTSOperatorsAreNotExecuted() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let percent = try #require(try store.insert(text: "100% cost"))
        let underscore = try #require(try store.insert(text: "a_b"))
        let substring = try #require(try store.insert(text: "invoice"))
        #expect(try store.keywordSearch("%").map(\.id) == [percent.id])
        #expect(try store.keywordSearch("_").map(\.id) == [underscore.id])
        #expect(try store.keywordSearch("vo").map(\.id) == [substring.id])
        #expect(try store.keywordSearch("invoice OR cost").isEmpty)
        #expect(try store.keywordSearch("\"\"\"").isEmpty)
        #expect(try store.keywordSearch("* : (").isEmpty)
    }

    @Test func pendingQueuesAreBoundedOrderedAndOCRPrecedesEmbedding() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let image = try #require(try store.insert(image: clipImage()))
        let oldest = context.now
        context.advance(seconds: 1)
        let text = try #require(try store.insert(text: "next"))
        #expect(try store.pendingOCR().map(\.id) == [image.id])
        #expect(try store.pendingEmbedding().map(\.id) == [text.id])
        #expect(try store.pendingWorkCount() == 2)
        #expect(try store.oldestPendingDate() == oldest)
        #expect(try store.pendingOCR(limit: 0).isEmpty)
        #expect(throws: ClipStore.Failure.self) {
            try store.setVector(id: image.id, vector: FakeEmbedder.vector(for: "no OCR yet"))
        }
        try store.setOCRText(id: image.id, text: "read image text")
        #expect(try store.pendingOCR().isEmpty)
        #expect(try store.pendingEmbedding(limit: 1).map(\.id) == [image.id])
        #expect(try store.item(id: image.id)?.embeddingText == "read image text")
        let fake = FakeEmbedder()
        for clip in try store.pendingEmbedding() {
            try store.setVector(id: clip.id, vector: fake.embedTexts([clip.embeddingText])[0])
        }
        #expect(fake.texts == 2)
        #expect(try store.pendingWorkCount() == 0)
        #expect(try store.oldestPendingDate() == nil)
    }

    @Test func disabledOversizeAndEmptyOCRDoNotStayPending() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(ocrPixels: 4))
        let disabled = try #require(try store.insert(image: clipImage("off"), ocrEnabled: false))
        let large = try #require(try store.insert(image: clipImage("large", width: 3, height: 2)))
        let empty = try #require(try store.insert(image: clipImage("empty")))
        let skipped = try #require(try store.insert(image: clipImage("skip")))
        #expect(try store.pendingOCR().map(\.id) == [empty.id, skipped.id])
        #expect(disabled.ocrState == .skipped)
        #expect(large.ocrState == .skipped)
        try store.setOCRText(id: empty.id, text: "  \n")
        try store.skipOCR(id: skipped.id)
        #expect(try store.pendingWorkCount() == 0)
    }

    @Test func cosineRanksFakeVectorsAndPersistsFloat16() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let bill = try #require(try store.insert(text: "the bill must be paid by Friday"))
        let weather = try #require(try store.insert(text: "sunny weather"))
        let unprocessed = try #require(try store.insert(text: "payment due"))
        let fake = FakeEmbedder()
        let vectors = try fake.embedTexts([bill.embeddingText, weather.embeddingText])
        try store.setVector(id: bill.id, vector: vectors[0].map { $0 * 3 })
        try store.setVector(id: weather.id, vector: vectors[1])
        let reopened = try context.store()
        let results = try reopened.cosineSearch(vector: vectors[0].map { $0 * 7 })
        #expect(results.first?.clip.id == bill.id)
        #expect(try #require(results.first?.score) > 0.999)
        #expect(!results.contains { $0.clip.id == unprocessed.id })
        #expect(try reopened.cosineSearch(vector: vectors[0], limit: 1).count == 1)
        var bytes: Int64 = 0
        try store.db.query("SELECT length(vec) FROM clip_vectors WHERE clip_id = ?", [.int(bill.id)]) { bytes = $0.int(0) }
        #expect(bytes == 768 * 2)
    }

    @Test func invalidVectorsAreRejectedWithoutCompletingWork() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let clip = try #require(try store.insert(text: "waiting"))
        for vector in [[Float](repeating: 0, count: 768), [Float](repeating: .nan, count: 768),
                       [Float](repeating: .infinity, count: 768), [1, 2, 3]] {
            #expect(throws: ClipStore.Failure.self) { try store.setVector(id: clip.id, vector: vector) }
        }
        #expect(try store.item(id: clip.id)?.embedState == .pending)
    }

    @Test func OCRUpdatesInvalidateOldVectorAndDeletedWorkCannotResurrectRows() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let clip = try #require(try store.insert(image: clipImage()))
        try store.setOCRText(id: clip.id, text: "old")
        try store.setVector(id: clip.id, vector: FakeEmbedder.vector(for: "old"))
        try store.setOCRText(id: clip.id, text: "new")
        #expect(try store.keywordSearch("old").isEmpty)
        #expect(try store.keywordSearch("new").map(\.id) == [clip.id])
        #expect(try store.cosineSearch(vector: FakeEmbedder.vector(for: "old")).isEmpty)
        #expect(try store.pendingEmbedding().map(\.id) == [clip.id])
        try store.delete(id: clip.id)
        let fresh = try #require(try store.insert(text: "fresh"))
        #expect(fresh.id != clip.id)
        try store.setOCRText(id: clip.id, text: "stale result")
        try store.setVector(id: clip.id, vector: FakeEmbedder.vector(for: "stale result"))
        #expect(try store.count() == 1)
        #expect(try store.item(id: fresh.id)?.embedState == .pending)
        #expect(try store.keywordSearch("stale").isEmpty)
    }
}

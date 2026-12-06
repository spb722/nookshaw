import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipSizeLimitTests {
    @Test func defaultsMatchSpecification() {
        let limits = ClipLimits()
        #expect(limits.textBytes == 1_048_576)
        #expect(limits.imageBytes == 26_214_400)
        #expect(limits.imagePixels == 50_000_000)
        #expect(limits.ocrPixels == 20_000_000)
        #expect(limits.storageBytes == 1_073_741_824)
    }

    @Test func textLimitCountsUTF8BytesAndLogsNoContents() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(textBytes: 4))
        #expect(try store.insert(text: "éé") != nil)
        #expect(try store.insert(text: "secret") == nil)
        #expect(try store.count() == 1)
        #expect(context.logs == ["clipboard: skipped (text size)"])
    }

    @Test func imageLimitsCheckSourcePNGThumbnailAndPixelsBeforeWriting() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(imageBytes: 8, imagePixels: 16))
        #expect(try store.insert(image: clipImage("png", thumbnail: nil, sourceBytes: 9)) == nil)
        #expect(try store.insert(image: clipImage("123456789", thumbnail: nil, sourceBytes: 1)) == nil)
        #expect(try store.insert(image: clipImage("png", thumbnail: "123456789")) == nil)
        #expect(try store.insert(image: clipImage("png", width: 5, height: 4)) == nil)
        #expect(try store.insert(image: clipImage("png", width: Int.max, height: Int.max)) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("images").path).isEmpty)
        #expect(try store.count() == 0)
        #expect(try store.insert(image: clipImage("12345678", thumbnail: nil, sourceBytes: 8, width: 4, height: 4)) != nil)
        #expect(throws: ClipStore.Failure.self) { try store.insert(image: clipImage(width: 0)) }
    }

    @Test func budgetEvictsOldestUnpinnedIncludingItsImageFiles() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(storageBytes: 12))
        let old = try #require(try store.insert(image: clipImage("123456", thumbnail: nil)))
        context.advance(seconds: 1)
        let pinned = try #require(try store.insert(text: "pinned"))
        try store.pin(id: pinned.id)
        context.advance(seconds: 1)
        let fresh = try #require(try store.insert(text: "newest"))
        #expect(try store.list().map(\.id) == [fresh.id, pinned.id])
        #expect(try store.storedBytes() == 12)
        #expect(!FileManager.default.fileExists(atPath: try #require(old.imagePath)))
        #expect(try store.keywordSearch("123456").isEmpty)
    }

    @Test func pinnedDataCanExceedBudgetAndIncomingClipMayBeEvicted() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(storageBytes: 8))
        let clip = try #require(try store.insert(image: clipImage("1234", thumbnail: nil)))
        try store.pin(id: clip.id)
        try store.setOCRText(id: clip.id, text: "sixsix")
        #expect(try store.storedBytes() == 10)
        #expect(try store.insert(text: "new") == nil)
        #expect(try store.count() == 1)
        #expect(try store.item(id: clip.id)?.pinned == true)
        #expect(try store.enforceBudget() == 0)
    }

    @Test func vectorsAndOCRCountAgainstBudgetAndDeletedReferencesRemain() throws {
        let context = try ClipTestContext()
        let store = try context.store(limits: ClipLimits(storageBytes: 1_540))
        let ref = context.folder.appendingPathComponent("user.txt")
        try Data(repeating: 7, count: 2_000).write(to: ref)
        let files = try #require(try store.insert(files: [ref]))
        context.advance(seconds: 1)
        let text = try #require(try store.insert(text: "clip"))
        try store.setVector(id: text.id, vector: FakeEmbedder.vector(for: "clip"))
        #expect(try store.item(id: files.id) == nil)
        #expect(try store.storedBytes() == 1_540)
        #expect(try Data(contentsOf: ref).count == 2_000)
    }
}

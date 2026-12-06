import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipClassifierTests {
    @Test func fileItemsTakePriorityAndKeepAllReferences() {
        let files = [URL(fileURLWithPath: "/a.txt"), URL(fileURLWithPath: "/b.txt")]
        let board = FakePasteboard([ClipType.text: "hello", ClipType.url: "https://example.com"],
                                   data: [ClipType.png: Data([1])], files: files)
        #expect(ClipClassifier.classify(board.snapshot) == .files(files))
        #expect(board.reads == 1)
    }

    @Test func pngWinsOverTiffAndText() {
        let board = FakePasteboard([ClipType.text: "https://example.com"],
                                   data: [ClipType.png: Data([1]), ClipType.tiff: Data([2])])
        #expect(ClipClassifier.classify(board.snapshot) == .image(data: Data([1]), type: ClipType.png))
        #expect(board.reads == 1)
    }

    @Test func tiffIsLeftForTheAppToConvert() {
        let board = FakePasteboard(data: [ClipType.tiff: Data([2])])
        #expect(ClipClassifier.classify(board.snapshot) == .image(data: Data([2]), type: ClipType.tiff))
    }

    @Test(arguments: ["https://example.com/a?q=b", "http://example.com", "mailto:person@example.com"])
    func singleURLTextIsALink(_ value: String) {
        #expect(ClipClassifier.classify(FakePasteboard([ClipType.text: value]).snapshot) == .link(URL(string: value)!))
    }

    @Test func explicitURLWinsOverTextAndSupportsOtherSchemes() {
        let board = FakePasteboard([ClipType.url: "zoommtg://example.com/join", ClipType.text: "Meeting"])
        #expect(ClipClassifier.classify(board.snapshot) == .link(URL(string: "zoommtg://example.com/join")!))
    }

    @Test(arguments: ["hello\nworld", "visit https://example.com", "https://a.test https://b.test",
                      "https://", "mailto:", "not-a-url", "file:///tmp/a", "ftp://example.com"])
    func otherTextStaysExact(_ value: String) {
        #expect(ClipClassifier.classify(FakePasteboard([ClipType.text: value]).snapshot) == .text(value))
    }

    @Test func invalidAndEmptyFlavorsFallBackWithoutCrashing() {
        #expect(ClipClassifier.classify(FakePasteboard().snapshot) == nil)
        #expect(ClipClassifier.classify(FakePasteboard([ClipType.text: ""]).snapshot) == nil)
        let board = FakePasteboard([ClipType.url: "not a URL", ClipType.text: "fallback"], data: [ClipType.png: Data()])
        #expect(ClipClassifier.classify(board.snapshot) == .text("fallback"))
        let snapshot = ClipboardSnapshot(types: [ClipType.fileURL], dataReader: { _ in Data("file:///tmp/a".utf8) })
        #expect(ClipClassifier.classify(snapshot) == .files([URL(fileURLWithPath: "/tmp/a")]))
    }
}

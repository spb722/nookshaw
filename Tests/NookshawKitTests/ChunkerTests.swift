import Foundation
import Testing
@testable import NookshawKit

@Suite struct ChunkerTests {
    /// Words as tokens: easy to reason about in a test.
    static let words: @Sendable (String) -> Int = { $0.split(whereSeparator: \.isWhitespace).count }

    static func pages(_ count: Int, wordsEach: Int) -> [TextPiece] {
        (1...count).map { page in
            TextPiece((1...wordsEach).map { "p\(page)w\($0)" }.joined(separator: " "), loc: Double(page))
        }
    }

    @Test func noChunkIsOverTheBudget() {
        let chunker = Chunker(budget: 50, count: Self.words)
        let long = (1...1000).map { "word\($0)" }.joined(separator: " ")
        let pieces = Self.pages(7, wordsEach: 33) + [TextPiece(long, loc: 8)]
            + [TextPiece("a\n\nb c\nd. e " + String(repeating: "x", count: 500), loc: 9)]
        let chunks = chunker.chunks(pieces)
        #expect(!chunks.isEmpty)
        for chunk in chunks {
            #expect(Self.words(chunk.text) <= 50)
            #expect(chunk.tokens == Self.words(chunk.text))
        }
        // Nothing lost: every word is still there, in order.
        let original = pieces.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
        let rejoined = chunks.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
        #expect(original == rejoined)
    }

    @Test func pagesStayWholeAndKeepTheirPlace() {
        let chunker = Chunker(budget: 100, count: Self.words)
        let chunks = chunker.chunks(Self.pages(5, wordsEach: 30))
        // 30 words a page: three pages fit, the fourth starts a new chunk.
        #expect(chunks.map(\.loc) == [1, 4])
        #expect(chunks.map(\.locEnd) == [3, 5])
        #expect(chunks[0].text.hasPrefix("p1w1 "))
        #expect(chunks[0].text.contains("p3w30"))
        #expect(chunks[1].text.hasPrefix("p4w1 "))
    }

    @Test func aBigPageIsCutAndEachPartKeepsItsPage() {
        let chunker = Chunker(budget: 40, count: Self.words)
        let chunks = chunker.chunks([TextPiece("intro", loc: 1)] + [Self.pages(2, wordsEach: 100)[1]])
        #expect(chunks.count >= 3)
        #expect(chunks.first?.loc == 1)
        // Everything after the intro came from page 2, and says so.
        for chunk in chunks.dropFirst() {
            #expect(chunk.loc == 2)
            #expect(chunk.locEnd == 2)
        }
    }

    @Test func cutsAtParagraphsBeforeLines() {
        let chunker = Chunker(budget: 6, count: Self.words)
        let text = "one two three\nfour five\n\nsix seven eight\nnine"
        let parts = chunker.fitting(text)
        #expect(parts == ["one two three\nfour five", "six seven eight\nnine"])
    }

    @Test func codeLinesKeepTheirRange() {
        let chunker = Chunker(budget: 1000)
        let chunks = chunker.chunks([TextPiece("func a() {}", loc: 1, locEnd: 40),
                                     TextPiece("func b() {}", loc: 41, locEnd: 80)])
        #expect(chunks.count == 1)
        #expect(chunks[0].loc == 1)
        #expect(chunks[0].locEnd == 80)
    }

    @Test func emptyPiecesAreSkipped() {
        let chunker = Chunker(budget: 10, count: Self.words)
        #expect(chunker.chunks([TextPiece("  \n "), TextPiece("")]).isEmpty)
    }

    @Test func aWordLongerThanTheBudgetIsCutInside() {
        let chunker = Chunker(budget: 10)   // the estimate: about 30 Latin characters
        let blob = String(repeating: "A", count: 300)
        let chunks = chunker.chunks([TextPiece(blob)])
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { Chunker.estimateTokens($0.text) <= 10 })
        #expect(chunks.map(\.text).joined() == blob)
    }

    @Test func theEstimateCountsOtherScriptsFiner() {
        #expect(Chunker.estimateTokens("") == 0)
        #expect(Chunker.estimateTokens("abcdefg") == 3)     // 7 / 3.5 × 1.1, rounded up
        #expect(Chunker.estimateTokens("কলকাতা") >= 6)      // one per character at least
    }

    @Test func budgetLeavesRoomForPromptAndAnswer() {
        #expect(Chunker.budget(contextTokens: 8192, promptTokens: 300, answerTokens: 512) == 7380)
        #expect(Chunker.budget(contextTokens: 100, promptTokens: 300, answerTokens: 512) == 1)
    }

    @Test func mapReduceCombinesUntilOneIsLeft() async throws {
        let chunker = Chunker(budget: 20, count: Self.words)
        let pieces = Self.pages(12, wordsEach: 15)   // 12 chunks
        let calls = Calls()
        let summary = try await chunker.mapReduce(pieces) { chunk in
            #expect(Self.words(chunk.text) <= 20)
            calls.add("map")
            return "s\(Int(chunk.loc ?? 0)) a b c d e"   // 6 words: three fit a group of 20
        } combine: { parts in
            #expect(Self.words(parts.joined(separator: "\n\n")) <= 20)
            calls.add("combine")
            return "c a b c d e"
        }
        #expect(summary == "c a b c d e")
        #expect(calls.list.filter { $0 == "map" }.count == 12)
        #expect(calls.list.filter { $0 == "combine" }.count >= 2)
    }

    @Test func mapReduceOfOneChunkIsJustTheMap() async throws {
        let chunker = Chunker(budget: 100, count: Self.words)
        let result = try await chunker.mapReduce([TextPiece("short text")]) { _ in "summary" } combine: { _ in
            Issue.record("nothing to combine")
            return ""
        }
        #expect(result == "summary")
    }

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        func add(_ call: String) { lock.withLock { calls.append(call) } }
        var list: [String] { lock.withLock { calls } }
    }
}

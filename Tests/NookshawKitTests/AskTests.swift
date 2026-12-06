import Foundation
import Testing
@testable import NookshawKit

func hit(_ path: String, kind: FileKind = .pdf, segment: SegmentKind = .page, id: Int64, loc: Double? = nil) -> SearchHit {
    SearchHit(path: path, kind: kind, score: 1, z: 3, cosine: 0.5, keywordRank: nil, segment: segment, segmentID: id,
              loc: loc, locEnd: nil, excerpt: nil, modified: 0, size: 0, info: [:])
}

/// Ask your files with `FakeLLM`: passages from search hits, citations mapped back to files and places (numbers that
/// name no passage dropped), NOT_FOUND, and no model call at all when search found nothing.
@Suite struct AskTests {
    /// The lease on p. 2, a recording at 12:05, a note: as `Ask.passages` makes them from hits.
    func passages() -> [AskPassage] {
        let texts: [Int64: SegmentText] = [
            1: SegmentText(id: 1, file: 1, path: "/docs/lease.pdf", kind: .page, loc: 2, locEnd: nil,
                           text: "The lease ends on 31 March 2027."),
            2: SegmentText(id: 2, file: 2, path: "/rec/call.m4a", kind: .audio, loc: 725, locEnd: 755,
                           text: "We agreed the rent stays the same."),
            3: SegmentText(id: 3, file: 3, path: "/docs/note.txt", kind: .chunk, loc: 1, locEnd: nil,
                           text: "Pets: one cat."),
        ]
        let hits = [hit("/docs/lease.pdf", id: 1, loc: 2), hit("/rec/call.m4a", kind: .audio, segment: .audio, id: 2),
                    hit("/docs/note.txt", kind: .doc, segment: .chunk, id: 3)]
        return Ask.passages(from: hits, segmentText: { texts[$0] }, fileText: { _ in nil })
    }

    @Test func passagesAreNumberedWithTheirPlaces() {
        let made = passages()
        #expect(made.map(\.number) == [1, 2, 3])
        #expect(made.map(\.passage.place) == ["p. 2", "at 12:05", ""])
        #expect(made[0].passage.fileName == "lease.pdf")
        let prompt = PromptBuilder.ask("When does the lease end?", passages: made.map(\.passage))
        #expect(prompt.messages[1].content.contains("[1] lease.pdf, p. 2\nThe lease ends on 31 March 2027."))
        #expect(prompt.messages[1].content.contains("[2] call.m4a, at 12:05"))
    }

    @Test func atMostTwoPassagesAFileAndEightInAll() {
        let hits = (1...12).map { hit("/docs/\($0 % 5).pdf", id: Int64($0), loc: Double($0)) }
        let made = Ask.passages(from: hits, segmentText: { id in
            SegmentText(id: id, file: id % 5, path: "", kind: .page, loc: Double(id), locEnd: nil, text: "page \(id)")
        }, fileText: { _ in nil })
        #expect(made.count == 8)
        #expect(Dictionary(grouping: made, by: \.path).values.allSatisfy { $0.count <= 2 })
        // A hit whose segment has no text (a picture) borrows its file's first text; none at all is left out.
        let picture = hit("/shots/a.png", kind: .screenshot, segment: .image, id: 50)
        let blank = hit("/shots/b.png", kind: .screenshot, segment: .image, id: 51)
        let borrowed = Ask.passages(from: [picture, blank], segmentText: { _ in nil }, fileText: { path in
            path == "/shots/a.png" ? SegmentText(id: 60, file: 9, path: path, kind: .ocr, loc: nil, locEnd: nil,
                                                 text: "Payment declined") : nil
        })
        #expect(borrowed.map(\.passage.text) == ["Payment declined"])
    }

    @Test func validCitationsMapToFilesAndPlaces() async throws {
        let fake = FakeLLM(replies: ["The lease ends on 31 March 2027 [1]. The rent stays the same [2, 1]."])
        let streamed = Recorder<String>()
        let answer = try await Ask.run("When does my lease end?", passages: passages(), provider: fake) { text in
            streamed.add(text)
        }
        #expect(!answer.notFound)
        #expect(answer.citations.map(\.number) == [1, 2])
        #expect(answer.citations[0].path == "/docs/lease.pdf" && answer.citations[0].place == "p. 2")
        #expect(answer.provider == "Fake")
        #expect(answer.parts.filter { if case .citation = $0 { true } else { false } }.count == 3)
        #expect(streamed.values.last == answer.text)   // it streamed
        #expect(fake.requests.count == 1)
    }

    @Test func outOfRangeCitationsAreNotLinks() async throws {
        let fake = FakeLLM(replies: ["It ends in March [1][7]. See also [0] and [x]."])
        let answer = try await Ask.run("When?", passages: passages(), provider: fake)
        #expect(answer.citations.map(\.number) == [1])
        #expect(answer.parts == [.text("It ends in March "), .citation(answer.citations[0]),
                                 .text("[7]. See also [0] and [x].")])
    }

    @Test func notFoundSaysSoAndListsWhatItLookedAt() async throws {
        let fake = FakeLLM(replies: ["NOT_FOUND"])
        let answer = try await Ask.run("What's my passport number?", passages: passages(), provider: fake)
        #expect(answer.notFound)
        #expect(answer.parts.isEmpty && answer.citations.isEmpty)
        #expect(answer.lookedAt == ["/docs/lease.pdf", "/rec/call.m4a", "/docs/note.txt"])
        // An answer citing nothing it was given is no answer either.
        let uncited = try await Ask.run("When?", passages: passages(), provider: FakeLLM(replies: ["In March [9]."]))
        #expect(uncited.notFound)
        #expect(Ask.mayBeNotFound("NOT_") && Ask.mayBeNotFound(" ") && !Ask.mayBeNotFound("The lease"))
    }

    @Test func emptyRetrievalCallsNoModel() async throws {
        let fake = FakeLLM(replies: ["The answer [1]"])
        let answer = try await Ask.run("Anything?", passages: [], provider: fake)
        #expect(answer.notFound && answer.provider == nil)
        #expect(fake.requests.isEmpty)
    }

    @Test func passagesTooLongForTheContextAreCutToFit() async throws {
        let long = String(repeating: "The tenant pays rent monthly. ", count: 400)
        let hits = (1...4).map { hit("/docs/\($0).pdf", id: Int64($0), loc: 1) }
        let made = Ask.passages(from: hits, segmentText: { id in
            SegmentText(id: id, file: id, path: "", kind: .page, loc: 1, locEnd: nil, text: long)
        }, fileText: { _ in nil })
        let fake = FakeLLM(replies: ["Monthly [1]."], contextTokens: 2048)
        let answer = try await Ask.run("How often is rent paid?", passages: made, provider: fake)
        #expect(!answer.notFound)
        let sent = try #require(fake.requests.first).map(\.content).joined(separator: "\n")
        #expect(Chunker.estimateTokens(sent) + 512 <= 2048)
    }

    @Test func stopKeepsThePartialAnswer() async throws {
        let fake = FakeLLM(replies: ["The lease ends on 31 March 2027 [1] and more words follow here"])
        fake.delay = 0.05
        let task = Task { try await Ask.run("When?", passages: passages(), provider: fake) }
        try await Task.sleep(nanoseconds: 180_000_000)
        task.cancel()
        let answer = try await task.value
        #expect(answer.stopped && !answer.notFound)
        #expect(answer.text.count < "The lease ends on 31 March 2027 [1] and more words follow here".count)
    }
}

/// Summarize with `FakeLLM`: a short item in one request, a long one map → reduce within the context, and an item with
/// no text answered without a model call.
@Suite struct SummarizeTests {
    @Test func aShortItemIsOneRequest() async throws {
        let fake = FakeLLM(replies: ["A lease for flat 4, ending 31 March 2027."])
        let result = try await Summarize.run(name: "lease.pdf", pieces: [TextPiece("Page one: the lease of flat 4.", loc: 1),
                                                                         TextPiece("Ends 31 March 2027.", loc: 2)],
                                             provider: fake)
        #expect(result.text == "A lease for flat 4, ending 31 March 2027.")
        #expect(result.parts == 1 && !result.noText && result.provider == "Fake")
        #expect(fake.requests.count == 1)
        #expect(fake.requests[0][1].content.contains("Page one: the lease of flat 4.\n\nEnds 31 March 2027."))
    }

    @Test func aLongItemIsMappedThenReducedWithinTheContext() async throws {
        let pages = (1...30).map { TextPiece(String(repeating: "Page \($0) talks about the budget. ", count: 40), loc: Double($0)) }
        let fake = FakeLLM(contextTokens: 1024) { messages in
            messages[0].content.contains("combine") ? "The whole budget." : "Part summary."
        }
        let progress = Recorder<SummaryProgress>()
        let result = try await Summarize.run(name: "budget.pdf", pieces: pages, provider: fake,
                                             onProgress: { progress.add($0) })
        #expect(result.text == "The whole budget.")
        #expect(result.parts > 1)
        let maps = fake.requests.filter { !$0[0].content.contains("combine") }
        #expect(maps.count == result.parts)
        #expect(fake.requests.count > result.parts)   // and at least one combine
        for request in fake.requests {
            #expect(Chunker.estimateTokens(request.map(\.content).joined(separator: "\n")) + 400 <= 1024)
        }
        #expect(progress.values.first == .reading(part: 1, of: result.parts))
        #expect(progress.values.last == .writing)
    }

    @Test func noTextMeansNoModelCall() async throws {
        let fake = FakeLLM(replies: ["anything"])
        let result = try await Summarize.run(name: "photo.jpg", pieces: [TextPiece("  \n")], provider: fake)
        #expect(result.noText && result.text == SummaryResult.noTextMessage)
        #expect(fake.requests.isEmpty)
        let none = try await Summarize.run(name: "empty.txt", pieces: [], provider: fake)
        #expect(none.noText && fake.requests.isEmpty)
    }

    @Test func plainTextLikeAClipboardItem() async throws {
        let fake = FakeLLM(replies: ["A note about the rent."])
        let result = try await Summarize.run(name: "Clipboard item", text: "The rent is due on the 1st.", provider: fake)
        #expect(result.text == "A note about the rent." && fake.requests.count == 1)
    }

    /// A model whose own count is twice the estimate (a script its tokenizer splits finely): the parts are cut
    /// smaller until they fit, instead of the summary failing as too long.
    @Test func partsTheEstimateUndercountsAreCutSmaller() async throws {
        let pages = (1...12).map { TextPiece(String(repeating: "Page \($0) talks about the budget. ", count: 40), loc: Double($0)) }
        let fake = FakeLLM(contextTokens: 1024) { messages in
            messages[0].content.contains("combine") ? "The whole budget." : "Part summary."
        }
        let fine = FineTokenizer(fake)
        let result = try await Summarize.run(name: "budget.pdf", pieces: pages, provider: fine)
        #expect(result.text == "The whole budget.")
        for request in fake.requests {
            #expect(try await fine.countTokens(request.map(\.content).joined(separator: "\n")) + 400 <= 1024)
        }
        // The same file checked part by part fits too.
        _ = try await Check.run("Is there a deposit?", name: "budget.pdf", pieces: pages, provider: fine)
    }

    /// The Mac got very hot halfway through a long summary: it stops before the next part, with the reason.
    @Test func aLongSummaryStopsBetweenPartsWhenTold() async throws {
        let pages = (1...30).map { TextPiece(String(repeating: "Page \($0) talks about the budget. ", count: 40), loc: Double($0)) }
        let fake = FakeLLM(replies: ["Part summary."], contextTokens: 1024)
        let asked = Recorder<Bool>()
        await #expect(throws: LLMError.unavailable("too hot")) {
            _ = try await Summarize.run(name: "budget.pdf", pieces: pages, provider: fake, mustStop: {
                asked.add(true)
                return "too hot"
            })
        }
        #expect(fake.requests.count == 1)   // the first part only
        #expect(asked.values.count == 1)
    }
}

/// `FakeLLM` with a token count twice the estimate.
final class FineTokenizer: LLMProvider, @unchecked Sendable {
    let fake: FakeLLM
    init(_ fake: FakeLLM) { self.fake = fake }
    var label: String { fake.label }
    var contextTokens: Int { fake.contextTokens }
    func countTokens(_ text: String) async throws -> Int { 2 * Chunker.estimateTokens(text) }
    func cancel() { fake.cancel() }
    func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double) -> AsyncThrowingStream<String, Error> {
        fake.generate(messages, maxTokens: maxTokens, temperature: temperature)
    }
}

/// Check with `FakeLLM`: yes, no and an extracted value with their quotes and places, and a quote that isn't in the
/// file rejected and the answer marked unverified.
@Suite struct CheckTests {
    let contract = [TextPiece("This agreement is between A and B.", loc: 1),
                    TextPiece("Signed on 3 May 2026 by both parties.\nThe fee is $4,000 a month.", loc: 4)]

    @Test func yesWithItsQuoteAndPage() async throws {
        let fake = FakeLLM(replies: ["VERDICT: YES\nQUOTE: Signed on 3 May 2026 by both parties."])
        let result = try await Check.run("Does this contract have a signature date?", name: "contract.pdf",
                                         pieces: contract, kind: .pdf, segment: .page, provider: fake)
        #expect(result.verdict == .yes && result.verified)
        #expect(result.quote == "Signed on 3 May 2026 by both parties.")
        #expect(result.loc == 4 && result.place == "p. 4")
        #expect(fake.requests[0][0].content.contains("VERDICT"))
    }

    @Test func no() async throws {
        let fake = FakeLLM(replies: ["VERDICT: NO\nQUOTE: \"This agreement is between A and B.\""])
        let result = try await Check.run("Is there a third party?", name: "contract.pdf", pieces: contract, kind: .pdf,
                                         segment: .page, provider: fake)
        #expect(result.verdict == .no && result.verified && result.place == "p. 1")
    }

    @Test func anExtractedValue() async throws {
        // Quoted across the line break, which counts.
        let fake = FakeLLM(replies: ["VERDICT: $4,000 a month\nQUOTE: both parties. The fee is $4,000"])
        let result = try await Check.run("What is the fee?", name: "contract.pdf", pieces: contract, provider: fake)
        #expect(result.verdict == .value("$4,000 a month") && result.verified && result.loc == 4)
    }

    @Test func aFabricatedQuoteIsRejected() async throws {
        let fake = FakeLLM(replies: ["VERDICT: YES\nQUOTE: Signed on 9 June 2026 by the director."])
        let result = try await Check.run("Is it signed?", name: "contract.pdf", pieces: contract, provider: fake)
        #expect(result.verdict == .yes)
        #expect(!result.verified && result.quote == nil)
        #expect(result.rejectedQuote == "Signed on 9 June 2026 by the director.")
    }

    @Test func notFoundAndEmptyFiles() async throws {
        let fake = FakeLLM(replies: ["VERDICT: NOT_FOUND"])
        let result = try await Check.run("Is there a pet clause?", name: "contract.pdf", pieces: contract, provider: fake)
        #expect(result.verdict == .notFound && !result.verified)
        let empty = FakeLLM(replies: ["VERDICT: YES"])
        let none = try await Check.run("Anything?", name: "photo.jpg", pieces: [], provider: empty)
        #expect(none.verdict == .notFound && empty.requests.isEmpty)
    }

    @Test func aLongFileIsCheckedPartByPartUntilAVerifiedAnswer() async throws {
        let pages = (1...20).map { TextPiece(String(repeating: "Nothing here on page \($0). ", count: 50), loc: Double($0)) }
            + [TextPiece("The deposit is 2,000 euros.", loc: 21)]
        let fake = FakeLLM(contextTokens: 1024) { messages in
            messages[1].content.contains("deposit is") ? "VERDICT: 2,000 euros\nQUOTE: The deposit is 2,000 euros."
                : "VERDICT: NOT_FOUND"
        }
        let result = try await Check.run("How much is the deposit?", name: "lease.pdf", pieces: pages, kind: .pdf,
                                         segment: .page, provider: fake)
        #expect(result.verdict == .value("2,000 euros") && result.verified && result.place == "p. 21")
        #expect(fake.requests.count > 1)
    }
}

final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Value] = []
    func add(_ value: Value) { lock.withLock { recorded.append(value) } }
    var values: [Value] { lock.withLock { recorded } }
}

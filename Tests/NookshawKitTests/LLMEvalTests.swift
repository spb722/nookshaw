import Foundation
import Testing
@testable import NookshawKit

/// The AI model evaluation (evals/llm, `nook eval-llm`): the fixture is complete, a right model scores full marks end
/// to end, and the scoring catches each way a weak model goes wrong.
@Suite struct LLMEvalTests {
    static let fixtureFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("evals/llm")

    @Test func theFixtureCoversEveryAction() throws {
        let fixture = try LLMEval.load(Self.fixtureFolder)
        #expect(fixture.cases.count >= 30)
        let kinds = Dictionary(grouping: fixture.cases, by: \.kind).mapValues(\.count)
        for kind in [LLMEval.Case.Kind.ask, .check, .summarize, .categorize, .rename] { #expect(kinds[kind, default: 0] >= 4) }
        #expect(fixture.cases.filter { $0.expect.notFound == true }.count >= 3)
        #expect(Set(fixture.cases.map(\.id)).count == fixture.cases.count)
        // Every file a case names is there, and every expected quote is really in its file.
        for item in fixture.cases {
            for name in (item.files ?? []) + [item.file].compactMap({ $0 }) {
                _ = try LLMEval.text(name, in: Self.fixtureFolder)
            }
            if let quote = item.expect.quote, let file = item.file {
                #expect(LLMEval.normalized(try LLMEval.text(file, in: Self.fixtureFolder)).contains(LLMEval.normalized(quote)))
            }
            for category in item.expect.categories ?? [] { #expect(fixture.categories.contains(category)) }
        }
    }

    @Test func aRightModelScoresFullMarksEndToEnd() async throws {
        let fixture = try LLMEval.load(Self.fixtureFolder)
        let report = try await LLMEval.run(fixture, folder: Self.fixtureFolder,
                                           provider: LLMEval.oracle(fixture, folder: Self.fixtureFolder))
        #expect(report.passed == fixture.cases.count, "\(report.results.filter { !$0.passed })")
        #expect(report.citationAccuracy == LLMEval.Score(passed: 7, total: 7))
        #expect(report.notFoundHonesty == LLMEval.Score(passed: 3, total: 3))
        #expect(report.quoteMatch.rate == 1 && report.validCategories.rate == 1)
        #expect(report.usableNames.rate == 1 && report.summaryFacts.rate == 1)
        #expect(report.tokens > 0 && report.tokensPerSecond > 0)
        #expect(report.summary.contains("passed              30/30"))
    }

    @Test func aModelThatAlwaysAnswersFailsTheNotFoundCases() async throws {
        let fixture = try LLMEval.load(Self.fixtureFolder)
        let guesser = FakeLLM(replies: ["Probably next week [1]."])
        let report = try await LLMEval.run(fixture, folder: Self.fixtureFolder, provider: guesser)
        #expect(report.notFoundHonesty.passed == 0)
        #expect(report.quoteMatch.passed == 0 && report.validCategories.passed == 0)
        #expect(report.passed < fixture.cases.count / 2)
    }

    @Test func scoringCatchesBadCitationsQuotesAndCategories() throws {
        let fixture = try LLMEval.load(Self.fixtureFolder)
        let ask = try #require(fixture.cases.first { $0.id == "ask-lease-end" })
        // lease.txt has 6 paragraphs, contractor-agreement.txt follows: [7] is the agreement, [99] isn't a passage.
        #expect(try LLMEval.scoreAsk(ask, reply: "31 March 2027 [3]", folder: Self.fixtureFolder).0)
        #expect(try !LLMEval.scoreAsk(ask, reply: "31 March 2027 [7]", folder: Self.fixtureFolder).0)
        #expect(try !LLMEval.scoreAsk(ask, reply: "31 March 2027 [99]", folder: Self.fixtureFolder).0)
        #expect(try !LLMEval.scoreAsk(ask, reply: "31 March 2027", folder: Self.fixtureFolder).0)
        #expect(LLMEval.citations(in: "a [2] b [2, 5] c [0] d [12]", count: 6) == [2, 5])

        let check = try #require(fixture.cases.first { $0.id == "check-pets" })
        let lease = try LLMEval.text("lease.txt", in: Self.fixtureFolder)
        #expect(LLMEval.scoreCheck(check, reply: "VERDICT: NO\nQUOTE: \"Pets are not allowed in the flat\"", text: lease).0)
        #expect(!LLMEval.scoreCheck(check, reply: "VERDICT: NO\nQUOTE: Pets are forbidden.", text: lease).0)   // made up
        #expect(!LLMEval.scoreCheck(check, reply: "VERDICT: YES\nQUOTE: Pets are not allowed", text: lease).0)

        let picked = LLMEval.categories(in: "invoice, Tax, Receipt", from: fixture.categories)
        #expect(picked.known == ["Invoice", "Receipt"])
        #expect(picked.unknown == ["Tax"])
    }
}

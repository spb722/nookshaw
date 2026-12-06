import Foundation
import Testing
@testable import NookshawKit

/// The prompts exactly as a provider receives them (through `FakeLLM`, which records each request). A change to a
/// prompt changes what every model answers, so it should show up here and be made on purpose.
@Suite struct PromptBuilderTests {
    /// Sends `prompt` to a fake model and returns what it got.
    func sent(_ prompt: Prompt) async throws -> [ChatMessage] {
        let llm = FakeLLM(replies: ["ok"])
        for try await _ in llm.generate(prompt.messages, maxTokens: prompt.maxTokens, temperature: prompt.temperature) {}
        return try #require(llm.requests.first)
    }

    @Test func ask() async throws {
        let prompt = PromptBuilder.ask("When does my lease end?", passages: [
            Passage(number: 1, fileName: "lease.pdf", place: "p. 4", text: "The term ends on 31 March 2027."),
            Passage(number: 2, fileName: "notes.txt", place: "", text: "Call the landlord."),
        ])
        #expect(prompt.temperature == 0.2)
        #expect(prompt.maxTokens == 512)
        #expect(try await sent(prompt) == [
            .system("You answer questions using only the numbered passages from the user's files. After each fact, "
                    + "cite the passage it came from by its number in square brackets, like [2]. Do not use anything "
                    + "you know from elsewhere. If the passages do not answer the question, reply with exactly "
                    + "NOT_FOUND and nothing else."),
            .user("""
                Passages:

                [1] lease.pdf, p. 4
                The term ends on 31 March 2027.

                [2] notes.txt
                Call the landlord.

                Question: When does my lease end?
                """),
        ])
    }

    @Test func summarize() async throws {
        let prompt = PromptBuilder.summarize("Invoice 42 from Stripe, $30.", fileName: "invoice.pdf", part: 2, parts: 3)
        #expect(try await sent(prompt) == [
            .system("You summarize files for their owner. Write a short, plain summary of the text: what it is and the "
                    + "facts that matter (names, dates, amounts, decisions). Use only what the text says. No preamble."),
            .user("File: invoice.pdf (part 2 of 3)\n\nInvoice 42 from Stripe, $30."),
        ])
        let whole = PromptBuilder.summarize("Short.", fileName: "a.txt")
        #expect(whole.messages[1] == .user("File: a.txt\n\nShort."))
    }

    @Test func combineSummaries() async throws {
        let prompt = PromptBuilder.combineSummaries(["First half.", "Second half."], fileName: "book.pdf")
        #expect(try await sent(prompt).last == .user("File: book.pdf\n\nPart 1:\nFirst half.\n\nPart 2:\nSecond half."))
    }

    @Test func check() async throws {
        let prompt = PromptBuilder.check("Is there a pet clause?", text: "No pets allowed.", fileName: "lease.pdf",
                                         place: "p. 2")
        #expect(prompt.temperature == 0)
        #expect(try await sent(prompt) == [
            .system("""
                You check one file for its owner. Answer the question using only the text below. Reply in exactly this form:
                VERDICT: the answer
                QUOTE: the sentence from the text that shows it, copied exactly
                For a yes/no question the answer is YES or NO. For a question that asks for a value, such as an amount, a date, a period or a name, the answer is that value as the text gives it, never YES.
                If the text does not say, reply with exactly: VERDICT: NOT_FOUND
                """),
            .user("File: lease.pdf, p. 2\n\nNo pets allowed.\n\nQuestion: Is there a pet clause?"),
        ])
    }

    @Test func categorize() async throws {
        let prompt = PromptBuilder.categorize(fileName: "receipt.png", text: "", categories: ["Invoice", "Receipt"])
        #expect(prompt.temperature == 0)
        #expect(try await sent(prompt) == [
            .system("You sort files into categories. Pick the categories from the list that fit the file, one or more. "
                    + "Reply with only the category names, exactly as written in the list, separated by commas."),
            .user("Categories:\n- Invoice\n- Receipt\n\nFile: receipt.png\n\n(no text)"),
        ])
    }

    @Test func rename() async throws {
        let prompt = PromptBuilder.rename(fileName: "Screenshot 2026-10-17 at 10.42.png",
                                          text: "Stripe dashboard: payment failed")
        #expect(prompt.temperature == 0.2)
        #expect(try await sent(prompt) == [
            .system("You suggest clear file names. From the file's contents, suggest a short descriptive name of 2 to 6 "
                    + "words, lowercase, words joined by hyphens, without the extension. Reply with only the name."),
            .user("Current name: Screenshot 2026-10-17 at 10.42.png\n\nStripe dashboard: payment failed"),
        ])
    }

    @Test func fakeStreamsWordsAndStopsOnCancel() async throws {
        let llm = FakeLLM(replies: ["one two three four"])
        var pieces: [String] = []
        for try await piece in llm.generate([.user("x")], maxTokens: 100, temperature: 0) { pieces.append(piece) }
        #expect(pieces == ["one", " two", " three", " four"])

        let slow = FakeLLM(replies: ["a b c d e f g h"])
        slow.delay = 0.02
        var seen = 0
        var ended: Error?
        do {
            for try await _ in slow.generate([.user("x")], maxTokens: 100, temperature: 0) {
                seen += 1
                if seen == 2 { slow.cancel() }
            }
        } catch {
            ended = error
        }
        #expect(ended is CancellationError)
        #expect(seen == 2)
    }
}

import Foundation

/// A request ready for a provider: the messages, room for the answer, and how freely to sample.
public struct Prompt: Sendable, Equatable {
    public let messages: [ChatMessage]
    public let maxTokens: Int
    public let temperature: Double
}

/// A retrieved passage as Ask shows it to the model: numbered, with its file and place, so `[n]` in the answer maps
/// back to a file and a page, moment or line.
public struct Passage: Sendable, Equatable {
    public let number: Int
    public let fileName: String
    /// Where in the file, as people say it: "p. 4", "at 12:05", "lines 10–24". Empty when the file has no places.
    public let place: String
    public let text: String

    public init(number: Int, fileName: String, place: String, text: String) {
        self.number = number
        self.fileName = fileName
        self.place = place
        self.text = text
    }
}

/// The prompts of the AI actions. Small local models follow short, plain instructions with a fixed reply format best,
/// and every format here is one the action's code checks (citations, NOT_FOUND, the verdict and its quote, category
/// names, a bare file name): what doesn't parse is dropped, never shown as if it were an answer.
public enum PromptBuilder {
    /// What the model says when the files don't answer; Ask shows "Not found in your files" instead.
    public static let notFound = "NOT_FOUND"

    // MARK: Ask your files

    public static func ask(_ question: String, passages: [Passage]) -> Prompt {
        let system = """
            You answer questions using only the numbered passages from the user's files. \
            After each fact, cite the passage it came from by its number in square brackets, like [2]. \
            Do not use anything you know from elsewhere. \
            If the passages do not answer the question, reply with exactly \(notFound) and nothing else.
            """
        let numbered = passages.map { passage in
            "[\(passage.number)] \(heading(passage.fileName, passage.place))\n\(passage.text)"
        }.joined(separator: "\n\n")
        return Prompt(messages: [.system(system), .user("Passages:\n\n\(numbered)\n\nQuestion: \(question)")],
                      maxTokens: 512, temperature: 0.2)
    }

    // MARK: Summarize

    /// A file's text, or one part of a long one (`part` of `parts`, the map step).
    public static func summarize(_ text: String, fileName: String, part: Int? = nil, parts: Int? = nil) -> Prompt {
        let which = part.map { " (part \($0) of \(parts ?? $0))" } ?? ""
        let system = """
            You summarize files for their owner. Write a short, plain summary of the text: what it is and the facts \
            that matter (names, dates, amounts, decisions). Use only what the text says. No preamble.
            """
        return Prompt(messages: [.system(system), .user("File: \(fileName)\(which)\n\n\(text)")],
                      maxTokens: 400, temperature: 0.3)
    }

    /// The parts' summaries into one (the reduce step).
    public static func combineSummaries(_ summaries: [String], fileName: String) -> Prompt {
        let system = """
            You combine summaries of consecutive parts of one file into a single short summary of the whole file. \
            Keep the facts that matter (names, dates, amounts, decisions) and drop repetition. Use only what the \
            summaries say. No preamble.
            """
        let numbered = summaries.enumerated().map { "Part \($0.offset + 1):\n\($0.element)" }.joined(separator: "\n\n")
        return Prompt(messages: [.system(system), .user("File: \(fileName)\n\n\(numbered)")],
                      maxTokens: 400, temperature: 0.3)
    }

    // MARK: Check a file

    /// A yes/no or "find this" question about one chunk of a file. The quote is checked against the file's text
    /// before it's shown, so it must be copied, not paraphrased. Greedy: the same question gets the same answer. A
    /// question asking for a value is told outright to answer with it: given only "YES, NO, or the value", Qwen3-4B
    /// answered YES to "How much is the deposit?" (the evaluation in add-on-demand-ai's design.md).
    public static func check(_ question: String, text: String, fileName: String, place: String = "") -> Prompt {
        let system = """
            You check one file for its owner. Answer the question using only the text below. Reply in exactly \
            this form:
            VERDICT: the answer
            QUOTE: the sentence from the text that shows it, copied exactly
            For a yes/no question the answer is YES or NO. For a question that asks for a value, such as an amount, \
            a date, a period or a name, the answer is that value as the text gives it, never YES.
            If the text does not say, reply with exactly: VERDICT: \(notFound)
            """
        return Prompt(messages: [.system(system),
                                 .user("File: \(heading(fileName, place))\n\n\(text)\n\nQuestion: \(question)")],
                      maxTokens: 200, temperature: 0)
    }

    // MARK: Categorize

    public static func categorize(fileName: String, text: String, categories: [String]) -> Prompt {
        let system = """
            You sort files into categories. Pick the categories from the list that fit the file, one or more. \
            Reply with only the category names, exactly as written in the list, separated by commas.
            """
        let list = categories.map { "- \($0)" }.joined(separator: "\n")
        let content = text.isEmpty ? "(no text)" : text
        return Prompt(messages: [.system(system), .user("Categories:\n\(list)\n\nFile: \(fileName)\n\n\(content)")],
                      maxTokens: 40, temperature: 0)
    }

    // MARK: Smart rename

    /// A name for the file from its contents; `RenameSuggestion.sanitize` makes it a safe file name after.
    public static func rename(fileName: String, text: String) -> Prompt {
        let system = """
            You suggest clear file names. From the file's contents, suggest a short descriptive name of 2 to 6 \
            words, lowercase, words joined by hyphens, without the extension. Reply with only the name.
            """
        let content = text.isEmpty ? "(no text)" : text
        return Prompt(messages: [.system(system), .user("Current name: \(fileName)\n\n\(content)")],
                      maxTokens: 24, temperature: 0.2)
    }

    private static func heading(_ fileName: String, _ place: String) -> String {
        place.isEmpty ? fileName : "\(fileName), \(place)"
    }
}

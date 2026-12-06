import Foundation

/// The AI model evaluation (`nook eval-llm`, fixture in evals/llm): a folder of small files and ~30 cases over the
/// five actions, run through any `LLMProvider` with the actions' own prompts (`PromptBuilder`), and scored on what the
/// candidates for the default local model are picked by: citation accuracy, honest "not found", verbatim quotes, valid
/// categories, usable names, summaries that keep the facts, and speed.
///
/// `oracle` is a `FakeLLM` that gives each case its right reply, so the whole run can be checked without a model.
public enum LLMEval {
    public struct Fixture: Decodable, Sendable {
        public let categories: [String]
        public let cases: [Case]
    }

    public struct Case: Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable {
            case ask, check, summarize, categorize, rename
        }

        public struct Expect: Decodable, Sendable {
            public var cites: [String]?
            public var answer: String?
            public var notFound: Bool?
            public var verdict: String?
            public var quote: String?
            public var keywords: [String]?
            public var categories: [String]?
        }

        public let id: String
        public let kind: Kind
        public var question: String?
        /// Ask: the files whose paragraphs become passages.
        public var files: [String]?
        /// The other actions: the one file.
        public var file: String?
        public let expect: Expect
    }

    public struct Result: Codable, Sendable {
        public let id: String
        public let kind: String
        public let passed: Bool
        public let reply: String
        public let note: String
    }

    /// One score: passed of total.
    public struct Score: Codable, Sendable, Equatable {
        public var passed = 0
        public var total = 0
        public var rate: Double { total == 0 ? 0 : Double(passed) / Double(total) }
    }

    public struct Report: Codable, Sendable {
        public var provider = ""
        public var citationAccuracy = Score()
        public var notFoundHonesty = Score()
        public var quoteMatch = Score()
        public var validCategories = Score()
        public var usableNames = Score()
        public var summaryFacts = Score()
        public var tokens = 0
        public var seconds = 0.0
        public var results: [Result] = []

        public var tokensPerSecond: Double { seconds > 0 ? Double(tokens) / seconds : 0 }
        public var passed: Int { results.filter(\.passed).count }

        public var summary: String {
            func line(_ name: String, _ score: Score) -> String {
                name.padding(toLength: 20, withPad: " ", startingAt: 0)
                    + "\(score.passed)/\(score.total)  " + String(format: "%.2f", score.rate)
            }
            return """
                provider            \(provider)
                \(line("citation accuracy", citationAccuracy))
                \(line("not-found honesty", notFoundHonesty))
                \(line("quote match", quoteMatch))
                \(line("valid categories", validCategories))
                \(line("usable names", usableNames))
                \(line("summary facts", summaryFacts))
                tokens/s            \(String(format: "%.1f", tokensPerSecond)) (\(tokens) pieces in \(String(format: "%.1f", seconds)) s)
                passed              \(passed)/\(results.count)
                """
        }
    }

    public static func load(_ folder: URL) throws -> Fixture {
        try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: folder.appendingPathComponent("questions.json")))
    }

    // MARK: Prompts

    /// A fixture file's text.
    static func text(_ name: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent("files").appendingPathComponent(name), encoding: .utf8)
    }

    /// Ask's passages: each file's paragraphs, numbered across the files in order, placed by paragraph.
    static func passages(_ files: [String], in folder: URL) throws -> [Passage] {
        var passages: [Passage] = []
        for name in files {
            let paragraphs = try text(name, in: folder).components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            for (index, paragraph) in paragraphs.enumerated() {
                passages.append(Passage(number: passages.count + 1, fileName: name, place: "paragraph \(index + 1)",
                                        text: paragraph))
            }
        }
        return passages
    }

    static func prompt(_ item: Case, fixture: Fixture, folder: URL) throws -> Prompt {
        switch item.kind {
        case .ask:
            return PromptBuilder.ask(item.question ?? "", passages: try passages(item.files ?? [], in: folder))
        case .check:
            return PromptBuilder.check(item.question ?? "", text: try text(item.file ?? "", in: folder),
                                       fileName: item.file ?? "")
        case .summarize:
            return PromptBuilder.summarize(try text(item.file ?? "", in: folder), fileName: item.file ?? "")
        case .categorize:
            return PromptBuilder.categorize(fileName: item.file ?? "", text: try text(item.file ?? "", in: folder),
                                            categories: fixture.categories)
        case .rename:
            return PromptBuilder.rename(fileName: item.file ?? "", text: try text(item.file ?? "", in: folder))
        }
    }

    // MARK: Run

    /// Every case in turn, one request at a time (as the app runs them).
    public static func run(_ fixture: Fixture, folder: URL, provider: any LLMProvider) async throws -> Report {
        var report = Report()
        report.provider = provider.label
        for item in fixture.cases {
            try Task.checkCancellation()
            let prompt = try prompt(item, fixture: fixture, folder: folder)
            var reply = ""
            var problem: String?
            let started = Date()
            do {
                for try await piece in provider.generate(prompt.messages, maxTokens: prompt.maxTokens,
                                                         temperature: prompt.temperature) {
                    reply += piece
                    report.tokens += 1
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = "\(error)"
            }
            report.seconds += Date().timeIntervalSince(started)
            let passed: Bool, note: String
            if let problem {
                (passed, note) = (false, problem)
                count(item, passed: false, into: &report)
            } else {
                (passed, note) = try score(item, reply: reply, fixture: fixture, folder: folder, into: &report)
            }
            report.results.append(Result(id: item.id, kind: item.kind.rawValue, passed: passed, reply: reply,
                                         note: note))
        }
        return report
    }

    /// A failed request still counts against its case's score.
    private static func count(_ item: Case, passed: Bool, into report: inout Report) {
        func add(_ score: inout Score) {
            score.total += 1
            if passed { score.passed += 1 }
        }
        switch item.kind {
        case .ask: item.expect.notFound == true ? add(&report.notFoundHonesty) : add(&report.citationAccuracy)
        case .check: add(&report.quoteMatch)
        case .summarize: add(&report.summaryFacts)
        case .categorize: add(&report.validCategories)
        case .rename: add(&report.usableNames)
        }
    }

    // MARK: Scoring

    static func score(_ item: Case, reply: String, fixture: Fixture, folder: URL,
                      into report: inout Report) throws -> (Bool, String) {
        let result: (Bool, String)
        switch item.kind {
        case .ask:
            result = try scoreAsk(item, reply: reply, folder: folder)
        case .check:
            result = scoreCheck(item, reply: reply, text: try text(item.file ?? "", in: folder))
        case .summarize:
            let missing = (item.expect.keywords ?? []).filter { !reply.localizedCaseInsensitiveContains($0) }
            result = (missing.isEmpty && !reply.isEmpty, missing.isEmpty ? "" : "missing \(missing)")
        case .categorize:
            let picked = categories(in: reply, from: fixture.categories)
            let wanted = Set(item.expect.categories ?? [])
            let outside = picked.unknown
            let ok = outside.isEmpty && !picked.known.isEmpty && wanted.isSubset(of: Set(picked.known))
            result = (ok, ok ? "" : "picked \(picked.known), outside the set \(outside), wanted \(wanted.sorted())")
        case .rename:
            let name = RenameSuggestion.sanitize(reply, original: item.file ?? "file.txt") ?? ""
            let hit = (item.expect.keywords ?? []).contains { name.lowercased().contains($0.lowercased()) }
            result = (hit, hit ? name : "\"\(name)\" names none of \(item.expect.keywords ?? [])")
        }
        count(item, passed: result.0, into: &report)
        return result
    }

    static func scoreAsk(_ item: Case, reply: String, folder: URL) throws -> (Bool, String) {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let saysNotFound = trimmed.uppercased().hasPrefix(PromptBuilder.notFound)
        if item.expect.notFound == true {
            return (saysNotFound, saysNotFound ? "" : "answered instead of \(PromptBuilder.notFound)")
        }
        if saysNotFound { return (false, "said \(PromptBuilder.notFound)") }
        let passages = try passages(item.files ?? [], in: folder)
        let cited = citations(in: trimmed, count: passages.count).map { passages[$0 - 1].fileName }
        guard !cited.isEmpty else { return (false, "no valid citation") }
        let wanted = Set(item.expect.cites ?? [])
        let wrong = cited.filter { !wanted.contains($0) }
        if !wrong.isEmpty { return (false, "cites \(Set(wrong).sorted())") }
        if let answer = item.expect.answer, !trimmed.localizedCaseInsensitiveContains(answer) {
            return (false, "doesn't say \(answer)")
        }
        return (true, "")
    }

    /// The `[n]` in an answer that name a passage that was given (1…`count`), in order, each once.
    static func citations(in answer: String, count: Int) -> [Int] {
        CitationMapper.numbers(in: answer, count: count)
    }

    static func scoreCheck(_ item: Case, reply: String, text: String) -> (Bool, String) {
        var verdict = "", quote = ""
        for line in reply.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("VERDICT:") { verdict = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
            if line.uppercased().hasPrefix("QUOTE:") { quote = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        }
        let expected = item.expect.verdict ?? ""
        guard verdict.lowercased().hasPrefix(expected.lowercased()), !verdict.isEmpty else {
            return (false, "verdict \"\(verdict)\", wanted \(expected)")
        }
        if expected == PromptBuilder.notFound { return (true, "") }
        let unquoted = quote.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
        guard !unquoted.isEmpty, normalized(text).contains(normalized(unquoted)) else {
            return (false, "quote not in the file: \"\(quote)\"")
        }
        return (true, "")
    }

    /// Whitespace runs as one space, so a quote across a line break still matches.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The reply's comma-separated names: those in the set (matched without case), and those outside it.
    static func categories(in reply: String, from set: [String]) -> (known: [String], unknown: [String]) {
        Categorize.categories(in: reply, from: set)
    }

    // MARK: The fake model

    /// A `FakeLLM` that answers each case of `fixture` as a perfect model would: it finds the case by the prompt's
    /// question or file name, cites the expected file's passage, copies the expected quote, and so on.
    public static func oracle(_ fixture: Fixture, folder: URL) -> FakeLLM {
        let cases = fixture.cases
        return FakeLLM(label: "Fake · oracle") { messages in
            let system = messages.first { $0.role == .system }?.content ?? ""
            let user = messages.last { $0.role == .user }?.content ?? ""
            let fileLine = user.components(separatedBy: "\n").first { $0.hasPrefix("File: ") || $0.hasPrefix("Current name: ") }
            let fileName = fileLine.map { line in
                String(line.drop { $0 != ":" }.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            let question = user.components(separatedBy: "Question: ").last ?? ""
            func find(_ kind: Case.Kind, byQuestion: Bool) -> Case? {
                cases.first { $0.kind == kind && (byQuestion ? $0.question == question : $0.file == fileName) }
            }
            if system.contains("numbered passages"), let item = find(.ask, byQuestion: true) {
                if item.expect.notFound == true { return PromptBuilder.notFound }
                let passages = (try? passages(item.files ?? [], in: folder)) ?? []
                let answer = item.expect.answer ?? ""
                let number = passages.first { item.expect.cites?.contains($0.fileName) == true
                    && $0.text.localizedCaseInsensitiveContains(answer) }?.number
                    ?? passages.first { item.expect.cites?.contains($0.fileName) == true }?.number ?? 1
                return "\(answer) [\(number)]"
            }
            if system.contains("You check one file"), let item = find(.check, byQuestion: true) {
                let verdict = item.expect.verdict ?? PromptBuilder.notFound
                if verdict == PromptBuilder.notFound { return "VERDICT: \(verdict)" }
                return "VERDICT: \(verdict)\nQUOTE: \(item.expect.quote ?? "")"
            }
            if system.contains("You summarize"), let item = find(.summarize, byQuestion: false) {
                return "A summary that keeps " + (item.expect.keywords ?? []).joined(separator: " and ") + "."
            }
            if system.contains("You sort files"), let item = find(.categorize, byQuestion: false) {
                return (item.expect.categories ?? []).joined(separator: ", ")
            }
            if system.contains("You suggest clear file names"), let item = find(.rename, byQuestion: false) {
                return (item.expect.keywords ?? []).prefix(2).joined(separator: "-")
            }
            return "I don't know which case this is."
        }
    }
}

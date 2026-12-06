import Foundation

/// What Check says about one file.
public struct CheckResult: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case yes, no, notFound
        /// The value asked for ("31 March 2027").
        case value(String)

        public var title: String {
            switch self {
            case .yes: "Yes"
            case .no: "No"
            case .notFound: "Not found in this file"
            case .value(let value): value
            }
        }
    }

    public let verdict: Verdict
    /// The text from the file that shows it, as it's written there; nil when the model gave none, or gave one that
    /// isn't in the file (then `verified` is false).
    public let quote: String?
    /// Where the quote is: its page, moment or line (`loc` as the index keeps it) and as people say it.
    public let loc: Double?
    public let place: String
    /// The quote was found in the file's text. An answer without that is shown as unverified.
    public let verified: Bool
    /// The quote the model gave that isn't in the file: never shown as evidence.
    public let rejectedQuote: String?
    public let provider: String?
    public let stopped: Bool

    /// Not found, as said without a model (a file with no text) or by one (`provider`).
    public static func notFound(provider: String? = nil, stopped: Bool = false) -> CheckResult {
        CheckResult(verdict: .notFound, quote: nil, loc: nil, place: "", verified: false, rejectedQuote: nil,
                    provider: provider, stopped: stopped)
    }
}

/// Check a file: a yes/no or "find this" question about one file, answered per part of the file (`Chunker`) with a
/// verdict and the quote that shows it. The quote is looked for in the file's text (whitespace aside) before it's shown;
/// one that isn't there is dropped and the answer marked unverified. The first part with a verified yes or value
/// settles it; otherwise the best of what the parts said.
public enum Check {
    /// The reply's verdict and quote (`VERDICT:` / `QUOTE:` lines, any case).
    public static func parse(_ reply: String) -> (verdict: CheckResult.Verdict?, quote: String?) {
        var verdict: String?, quote: String?
        for line in reply.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("VERDICT:") {
                verdict = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if line.uppercased().hasPrefix("QUOTE:") {
                quote = String(line.dropFirst(6)).trimmingCharacters(in: CharacterSet.whitespaces
                    .union(CharacterSet(charactersIn: "\"“”'‘’")))
            }
        }
        let parsed: CheckResult.Verdict? = verdict.flatMap { text in
            let word = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!\"'*")).uppercased()
            if word.isEmpty { return nil }
            if word.hasPrefix(PromptBuilder.notFound) || word == "NOT FOUND" { return .notFound }
            if word == "YES" || word.hasPrefix("YES,") || word.hasPrefix("YES ") { return .yes }
            if word == "NO" || word.hasPrefix("NO,") || word.hasPrefix("NO ") { return .no }
            return .value(text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'*")))
        }
        return (parsed, quote.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Whitespace runs as one space, so a quote across a line break still matches.
    public static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The piece of the file that holds `quote` (the first one), or nil when no piece does: then it's not evidence.
    public static func locate(_ quote: String, in pieces: [TextPiece]) -> TextPiece? {
        let needle = normalized(quote)
        guard !needle.isEmpty else { return nil }
        if let piece = pieces.first(where: { normalized($0.text).contains(needle) }) { return piece }
        // A quote across two pieces (a sentence over a page break) counts too, at the first page.
        for (index, piece) in pieces.enumerated().dropLast()
        where normalized(piece.text + " " + pieces[index + 1].text).contains(needle) {
            return piece
        }
        return nil
    }

    public static func run(_ question: String, name: String, pieces: [TextPiece], kind: FileKind = .doc,
                           segment: SegmentKind = .chunk, provider: any LLMProvider,
                           mustStop: @Sendable () async -> String? = { nil },
                           onProgress: @Sendable (_ part: Int, _ of: Int) -> Void = { _, _ in }) async throws -> CheckResult {
        let texts = pieces.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !texts.isEmpty else {
            return .notFound()
        }
        let empty = PromptBuilder.check(question, text: "", fileName: name, place: "p. 9999")
        let promptTokens = try await provider.countTokens(Ask.text(of: empty))
        let chunker = Chunker(budget: Summarize.safe(Chunker.budget(contextTokens: provider.contextTokens,
                                                                    promptTokens: promptTokens,
                                                                    answerTokens: empty.maxTokens)))
        let chunks = try await Summarize.fitted(chunker.chunks(texts), budget: chunker.budget, provider: provider) {
            PromptBuilder.check(question, text: $0, fileName: name, place: "p. 9999")
        }
        var best: CheckResult?
        func rank(_ result: CheckResult) -> Int {
            switch (result.verdict, result.verified) {
            case (.yes, true), (.value, true): 5
            case (.no, true): 4
            case (.yes, false), (.value, false): 3
            case (.no, false): 2
            case (.notFound, _): 1
            }
        }
        do {
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                // A long file is many requests: the power rules again before each after the first (`Summarize`).
                if index > 0, let why = await mustStop() { throw LLMError.unavailable(why) }
                onProgress(index + 1, chunks.count)
                let place = Ask.place(segment, kind: kind, loc: chunk.loc, locEnd: nil)
                let reply = try await Summarize.stream(PromptBuilder.check(question, text: chunk.text, fileName: name,
                                                                           place: place),
                                                       provider) { _ in }
                let result = judge(reply, pieces: texts, kind: kind, segment: segment, provider: provider.label)
                if best == nil || rank(result) > rank(best!) { best = result }
                if rank(result) == 5 { break }
            }
        } catch is CancellationError {
            let so = best ?? .notFound(provider: provider.label, stopped: true)
            return CheckResult(verdict: so.verdict, quote: so.quote, loc: so.loc, place: so.place,
                               verified: so.verified, rejectedQuote: so.rejectedQuote, provider: provider.label,
                               stopped: true)
        }
        return best ?? .notFound(provider: provider.label)
    }

    /// One reply judged against the file's text: its quote kept only when it's in the file.
    public static func judge(_ reply: String, pieces: [TextPiece], kind: FileKind = .doc, segment: SegmentKind = .chunk,
                             provider: String?) -> CheckResult {
        let (verdict, quote) = parse(reply)
        guard let verdict, verdict != .notFound else { return .notFound(provider: provider) }
        guard let quote, let piece = locate(quote, in: pieces) else {
            return CheckResult(verdict: verdict, quote: nil, loc: nil, place: "", verified: false,
                               rejectedQuote: quote, provider: provider, stopped: false)
        }
        return CheckResult(verdict: verdict, quote: quote, loc: piece.loc,
                           place: Ask.place(segment, kind: kind, loc: piece.loc, locEnd: piece.locEnd),
                           verified: true, rejectedQuote: nil, provider: provider, stopped: false)
    }
}

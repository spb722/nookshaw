import Foundation

/// A stretch of a file's text and where it is: a PDF page, a document's passage, a code file's lines or a moment of a
/// recording (`loc` as the index keeps it; see `SegmentText`).
public struct TextPiece: Sendable, Equatable {
    public let text: String
    public let loc: Double?
    public let locEnd: Double?

    public init(_ text: String, loc: Double? = nil, locEnd: Double? = nil) {
        self.text = text
        self.loc = loc
        self.locEnd = locEnd
    }
}

/// Text that fits one request, and the places it came from: `loc` is the first piece's, `locEnd` the last one's end.
public struct Chunk: Sendable, Equatable {
    public let text: String
    public let loc: Double?
    public let locEnd: Double?
    public let tokens: Int
}

/// Cuts a file's text into chunks that fit the model's context next to the prompt and the answer, so no request is ever
/// over the limit. Pieces (pages, passages) are kept whole and packed together while they fit; a piece too big alone is
/// cut at paragraphs, then lines, then sentences, then words, and only then inside a word. Long work runs map → reduce:
/// each chunk on its own, then the results together, again, until one is left.
///
/// `count` is the model's token count: the local helper's real one (`LocalLLM.countTokens`, gathered beforehand) or
/// `estimateTokens` for cloud models.
public struct Chunker: Sendable {
    public let budget: Int
    private let count: @Sendable (String) -> Int
    static let joint = "\n\n"

    public init(budget: Int, count: @escaping @Sendable (String) -> Int = Chunker.estimateTokens) {
        self.budget = max(1, budget)
        self.count = count
    }

    /// Tokens left for the file's text: the context, minus the prompt around it, minus room for the answer.
    public static func budget(contextTokens: Int, promptTokens: Int, answerTokens: Int) -> Int {
        max(1, contextTokens - promptTokens - answerTokens)
    }

    /// A guess at tokens for providers that can't count: about 3.5 characters per token for Latin text, one per
    /// character for other scripts (Bengali, Arabic and CJK split far finer), plus 10% to be safe.
    public static func estimateTokens(_ text: String) -> Int {
        var latin = 0, other = 0
        for scalar in text.unicodeScalars {
            if scalar.value < 0x250 { latin += 1 } else { other += 1 }
        }
        return Int((Double(latin) / 3.5 + Double(other)) * 1.1 + 0.999)
    }

    // MARK: Chunks

    public func chunks(_ pieces: [TextPiece]) -> [Chunk] {
        var chunks: [Chunk] = []
        var text = "", first: TextPiece?, last: TextPiece?
        func close() {
            guard let first, let last, !text.isEmpty else { return }
            chunks.append(Chunk(text: text, loc: first.loc, locEnd: last.locEnd ?? last.loc, tokens: count(text)))
        }
        for piece in pieces {
            let trimmed = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for part in fitting(trimmed) {
                let place = TextPiece(part, loc: piece.loc, locEnd: piece.locEnd)
                let joined = text.isEmpty ? part : text + Self.joint + part
                if !text.isEmpty, count(joined) <= budget {
                    text = joined
                    last = place
                } else {
                    close()
                    (text, first, last) = (part, place, place)
                }
            }
        }
        close()
        return chunks
    }

    /// `text` in parts that each fit the budget, cut at the gentlest boundary that does it.
    func fitting(_ text: String) -> [String] {
        guard count(text) > budget else { return [text] }
        return split(text, at: ["\n\n", "\n", ". ", " "])
    }

    private func split(_ text: String, at boundaries: [String]) -> [String] {
        guard count(text) > budget else { return [text] }
        guard let boundary = boundaries.first else { return splitCharacters(text) }
        // Each part keeps its boundary, so packed parts read as the original did.
        var parts = text.components(separatedBy: boundary)
        for index in parts.indices.dropLast() { parts[index] += boundary }
        guard parts.count > 1 else { return split(text, at: Array(boundaries.dropFirst())) }
        var result: [String] = []
        var current = ""
        for part in parts {
            if count(current + part) <= budget {
                current += part
                continue
            }
            if !current.isEmpty { result.append(current) }
            current = ""
            if count(part) <= budget {
                current = part
            } else {
                result += split(part, at: Array(boundaries.dropFirst()))
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The last resort, a "word" longer than the budget (a base64 blob, a long URL): as many characters as fit.
    private func splitCharacters(_ text: String) -> [String] {
        var result: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            // Binary search for the longest prefix that fits; at least one character, so it always ends.
            var low = 1, high = rest.count
            while low < high {
                let middle = (low + high + 1) / 2
                if count(String(rest.prefix(middle))) <= budget { low = middle } else { high = middle - 1 }
            }
            result.append(String(rest.prefix(low)))
            rest = rest.dropFirst(low)
        }
        return result
    }

    // MARK: Map → reduce

    /// `texts` (the results of a map round) in groups that fit the budget together, in order. A text too long on its
    /// own is cut first.
    public func groups(_ texts: [String]) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        for text in texts.flatMap(fitting) {
            if !current.isEmpty, count((current + [text]).joined(separator: Self.joint)) > budget {
                groups.append(current)
                current = []
            }
            current.append(text)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// Runs `map` on each chunk of `pieces`, then `combine` on groups of the results that fit, round after round, until
    /// one result is left (a long file's summary: each part summed up, then the summaries). Gives up when a round
    /// doesn't shrink anything, rather than looping.
    public func mapReduce(_ pieces: [TextPiece], map: (Chunk) async throws -> String,
                          combine: ([String]) async throws -> String) async throws -> String {
        var results: [String] = []
        for chunk in chunks(pieces) {
            try Task.checkCancellation()
            results.append(try await map(chunk))
        }
        guard !results.isEmpty else { return "" }
        if results.count == 1 { return results[0] }
        while true {
            let groups = groups(results)
            if groups.count == 1 { return try await combine(groups[0]) }
            guard groups.count < results.count else {
                throw LLMError.failed("the partial answers are too long to combine")
            }
            var next: [String] = []
            for group in groups {
                try Task.checkCancellation()
                next.append(group.count == 1 ? group[0] : try await combine(group))
            }
            results = next
        }
    }
}

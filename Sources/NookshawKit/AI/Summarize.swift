import Foundation

/// What Summarize gives back.
public struct SummaryResult: Sendable, Equatable {
    public let text: String
    /// The item had no text (a photo without words, an empty file): nothing was sent to a model.
    public let noText: Bool
    /// How many parts a long item was read in (1 for one that fit).
    public let parts: Int
    public let provider: String?
    public let stopped: Bool

    public static let noTextMessage = "There's no text in this item to summarize."

    /// The answer for an item without text: no model was asked.
    public static let nothingToSummarize = SummaryResult(text: noTextMessage, noText: true, parts: 0, provider: nil,
                                                         stopped: false)
}

/// Where a summary is: reading part 2 of 5, or writing the summary (the step whose words stream).
public enum SummaryProgress: Sendable, Equatable {
    case reading(part: Int, of: Int)
    case writing
}

/// Summarize a file or a clipboard item from its text. An item that fits is summed up in one request; a long one map →
/// reduce (`Chunker`): each part on its own, then the parts' summaries together. Only the last request streams into
/// `onText`; the parts before it report `onProgress`. No text: says so and calls no model. `mustStop` is asked
/// before each part after the first (a long file is many requests): a reason there ends it with that reason, as when
/// the Mac got very hot meanwhile.
public enum Summarize {
    public static func run(name: String, pieces: [TextPiece], provider: any LLMProvider,
                           mustStop: @Sendable () async -> String? = { nil },
                           onProgress: @Sendable (SummaryProgress) -> Void = { _ in },
                           onText: @Sendable (String) -> Void = { _ in }) async throws -> SummaryResult {
        guard pieces.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return .nothingToSummarize
        }
        let empty = PromptBuilder.summarize("", fileName: name, part: 99, parts: 99)
        let promptTokens = try await provider.countTokens(Ask.text(of: empty))
        let budget = Chunker.budget(contextTokens: provider.contextTokens, promptTokens: promptTokens,
                                    answerTokens: empty.maxTokens)
        let chunker = Chunker(budget: safe(budget))
        let chunks = try await fitted(chunker.chunks(pieces), budget: chunker.budget, provider: provider) {
            PromptBuilder.summarize($0, fileName: name, part: 99, parts: 99)
        }
        var stopped = false
        var final = ""
        do {
            if chunks.count == 1 {
                onProgress(.writing)
                final = try await stream(PromptBuilder.summarize(chunks[0].text, fileName: name), provider, onText)
            } else {
                var results: [String] = []
                for (index, chunk) in chunks.enumerated() {
                    try Task.checkCancellation()
                    if index > 0, let why = await mustStop() { throw LLMError.unavailable(why) }
                    onProgress(.reading(part: index + 1, of: chunks.count))
                    results.append(try await collect(PromptBuilder.summarize(chunk.text, fileName: name,
                                                                             part: index + 1, parts: chunks.count),
                                                     provider))
                }
                // The summaries together, in groups that fit, until one group is left: that one streams.
                let combineEmpty = PromptBuilder.combineSummaries([], fileName: name)
                let combineTokens = try await provider.countTokens(Ask.text(of: combineEmpty))
                let reducer = Chunker(budget: safe(Chunker.budget(contextTokens: provider.contextTokens,
                                                                  promptTokens: combineTokens + 64,
                                                                  answerTokens: combineEmpty.maxTokens)))
                while true {
                    let groups = reducer.groups(results)
                    if groups.count == 1 {
                        if let why = await mustStop() { throw LLMError.unavailable(why) }
                        onProgress(.writing)
                        final = try await stream(PromptBuilder.combineSummaries(groups[0], fileName: name), provider,
                                                 onText)
                        break
                    }
                    guard groups.count < results.count else {
                        throw LLMError.failed("the partial summaries are too long to combine")
                    }
                    var next: [String] = []
                    for group in groups {
                        try Task.checkCancellation()
                        if let why = await mustStop() { throw LLMError.unavailable(why) }
                        next.append(group.count == 1 ? group[0]
                                    : try await collect(PromptBuilder.combineSummaries(group, fileName: name), provider))
                    }
                    results = next
                }
            }
        } catch is CancellationError {
            stopped = true
        }
        if Task.isCancelled { stopped = true }
        return SummaryResult(text: final.trimmingCharacters(in: .whitespacesAndNewlines), noText: false,
                             parts: chunks.count, provider: provider.label, stopped: stopped)
    }

    /// Plain text (a clipboard item) as one piece.
    public static func run(name: String, text: String, provider: any LLMProvider,
                           onProgress: @Sendable (SummaryProgress) -> Void = { _ in },
                           onText: @Sendable (String) -> Void = { _ in }) async throws -> SummaryResult {
        try await run(name: name, pieces: [TextPiece(text)], provider: provider, onProgress: onProgress,
                      onText: onText)
    }

    /// The chunker counts with the estimate (it counts often, and synchronously); 15% is kept spare in case the
    /// model's own count comes out higher. `stream` checks the real count before anything is sent.
    static func safe(_ budget: Int) -> Int { max(1, budget * 85 / 100) }

    /// `chunks` checked with the model's own count (a quick tokenize for the local model): a chunk the estimate
    /// undercounted, as for scripts the tokenizer splits finer than a token a character (Bengali, say), is cut smaller
    /// until its `prompt` fits, rather than the whole request failing as too long.
    static func fitted(_ chunks: [Chunk], budget: Int, provider: any LLMProvider,
                       prompt: (String) -> Prompt) async throws -> [Chunk] {
        var fitted: [Chunk] = []
        for chunk in chunks {
            let request = prompt(chunk.text)
            let tokens = try await provider.countTokens(Ask.text(of: request)) + request.maxTokens
            if tokens <= provider.contextTokens {
                fitted.append(chunk)
                continue
            }
            let smaller = Chunker(budget: budget / 2)
            let parts = smaller.chunks([TextPiece(chunk.text, loc: chunk.loc, locEnd: chunk.locEnd)])
            guard budget / 2 >= 16, parts.count > 1 else {
                throw LLMError.tooLong(tokens: tokens, limit: provider.contextTokens)
            }
            fitted += try await self.fitted(parts, budget: smaller.budget, provider: provider, prompt: prompt)
        }
        return fitted
    }

    static func collect(_ prompt: Prompt, _ provider: any LLMProvider) async throws -> String {
        try await stream(prompt, provider) { _ in }
    }

    /// Sends `prompt` (never one over the model's context) and streams the reply so far into `onText`.
    static func stream(_ prompt: Prompt, _ provider: any LLMProvider,
                       _ onText: @Sendable (String) -> Void) async throws -> String {
        let tokens = try await provider.countTokens(Ask.text(of: prompt)) + prompt.maxTokens
        guard tokens <= provider.contextTokens else {
            throw LLMError.tooLong(tokens: tokens, limit: provider.contextTokens)
        }
        var reply = ""
        for try await piece in provider.generate(prompt.messages, maxTokens: prompt.maxTokens,
                                                 temperature: prompt.temperature) {
            reply += piece
            onText(reply)
        }
        return reply
    }
}

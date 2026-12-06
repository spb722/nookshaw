import Foundation

/// A provider without a model, for tests and `nook eval-llm` dry runs: answers come from `respond` (or a fixed
/// list, in turn), streamed word by word. It records every request, so a test can see exactly what was sent.
public final class FakeLLM: LLMProvider, @unchecked Sendable {
    public let label: String
    public let contextTokens: Int
    /// Pause before each piece, so a test can cancel halfway.
    public var delay: TimeInterval = 0
    private let respond: @Sendable ([ChatMessage]) -> String
    private let lock = NSLock()
    private var recorded: [[ChatMessage]] = []
    private var cancelled = false

    public init(label: String = "Fake", contextTokens: Int = 8192,
                respond: @escaping @Sendable ([ChatMessage]) -> String) {
        self.label = label
        self.contextTokens = contextTokens
        self.respond = respond
    }

    /// Answers `replies` in turn (the last one again once they run out).
    public convenience init(replies: [String], label: String = "Fake", contextTokens: Int = 8192) {
        let turn = Counter()
        self.init(label: label, contextTokens: contextTokens) { _ in
            let index = turn.next()
            return replies.isEmpty ? "" : replies[min(index, replies.count - 1)]
        }
    }

    /// Every request so far, in order.
    public var requests: [[ChatMessage]] { lock.withLock { recorded } }

    /// The estimate cloud providers use (`Chunker.estimateTokens`), so tests see the same budgets.
    public func countTokens(_ text: String) async throws -> Int { Chunker.estimateTokens(text) }

    public func cancel() { lock.withLock { cancelled = true } }

    public func generate(_ messages: [ChatMessage], maxTokens: Int,
                         temperature: Double) -> AsyncThrowingStream<String, Error> {
        lock.withLock {
            recorded.append(messages)
            cancelled = false
        }
        let reply = respond(messages)
        let delay = delay
        return AsyncThrowingStream { continuation in
            let task = Task {
                // Words with the space before them, as a model streams them.
                var pieces: [String] = []
                for (index, word) in reply.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
                    pieces.append(index == 0 ? String(word) : " " + word)
                }
                for piece in pieces.prefix(max(1, maxTokens)) {
                    if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    if Task.isCancelled || self.lock.withLock({ self.cancelled }) {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    continuation.yield(piece)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
    }
}

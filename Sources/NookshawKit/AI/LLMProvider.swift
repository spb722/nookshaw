import Foundation

/// One message of a chat prompt, as every provider takes it (the local helper applies the model's chat template).
public struct ChatMessage: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable {
        case system, user, assistant
    }

    public let role: Role
    public let content: String

    public init(_ role: Role, _ content: String) {
        self.role = role
        self.content = content
    }

    public static func system(_ content: String) -> ChatMessage { ChatMessage(.system, content) }
    public static func user(_ content: String) -> ChatMessage { ChatMessage(.user, content) }
}

/// How a generation ended, and how fast it went (the local helper's `done` line).
public struct GenerationStats: Codable, Sendable, Equatable {
    /// "end" (the model finished), "length" (`maxTokens` reached) or "cancelled".
    public let stopped: String
    public let promptTokens: Int
    public let tokens: Int
    public let seconds: Double

    public init(stopped: String, promptTokens: Int, tokens: Int, seconds: Double) {
        self.stopped = stopped
        self.promptTokens = promptTokens
        self.tokens = tokens
        self.seconds = seconds
    }

    public var tokensPerSecond: Double { seconds > 0 ? Double(tokens) / seconds : 0 }
}

/// A language model the AI actions can call: the local model in its helper (`LocalLLM`), a cloud provider, or
/// `FakeLLM` in tests. The actions never know which one runs. Nothing here starts on its own: a provider does work only
/// when an action the user started calls `generate` or `countTokens`.
public protocol LLMProvider: AnyObject, Sendable {
    /// What the answer is labelled with, e.g. "Local · Qwen3 4B".
    var label: String { get }
    /// The most tokens one request may hold, prompt and answer together.
    var contextTokens: Int { get }
    /// Tokens in `text` as this model counts them (an estimate where the provider can't say).
    func countTokens(_ text: String) async throws -> Int
    /// The answer as it's produced, piece by piece. Cancelling (`cancel()`, or dropping the stream) ends it with
    /// `CancellationError` within about a token.
    func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double) -> AsyncThrowingStream<String, Error>
    /// Stops whatever this provider is generating.
    func cancel()
}

public enum LLMError: Error, CustomStringConvertible, Equatable {
    case unavailable(String), failed(String), tooLong(tokens: Int, limit: Int)

    public var description: String {
        switch self {
        case .unavailable(let why): "AI model unavailable: \(why)"
        case .failed(let why): "AI model error: \(why)"
        case .tooLong(let tokens, let limit): "the request is \(tokens) tokens, over the model's \(limit)"
        }
    }
}

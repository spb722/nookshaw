// URLSession's byte streams are Apple's only (FoundationNetworking has none): cloud providers are macOS-only for now.
#if !canImport(FoundationNetworking)
import Foundation

/// The cloud providers' common part: one streamed HTTPS request per `generate`, read as server-sent events, through
/// the `URLSession` it's given (tests give one with a stub `URLProtocol`). The key is asked for only as the request is
/// built, so a provider that's never used never reads it. Errors carry the HTTP status and the provider's message,
/// never the key.
///
/// Only created when AI is on and a cloud provider is picked (`AIProviders`); local-only mode has no session at all.
public class CloudLLM: LLMProvider, @unchecked Sendable {
    public let label: String
    public let contextTokens: Int
    public let model: String
    private let session: URLSession
    private let key: @Sendable () throws -> String?
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(label: String, model: String, contextTokens: Int, session: URLSession,
         key: @escaping @Sendable () throws -> String?) {
        self.label = label
        self.model = model
        self.contextTokens = contextTokens
        self.session = session
        self.key = key
    }

    /// Cloud models count differently and don't say beforehand: the chunker's estimate, which leaves a margin.
    public func countTokens(_ text: String) async throws -> Int { Chunker.estimateTokens(text) }

    public func cancel() {
        let running = lock.withLock { Array(tasks.values) }
        running.forEach { $0.cancel() }
    }

    public func generate(_ messages: [ChatMessage], maxTokens: Int,
                         temperature: Double) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()
            let task = Task { [self] in
                defer { _ = lock.withLock { tasks.removeValue(forKey: id) } }
                do {
                    guard let key = try key(), !key.isEmpty else {
                        throw LLMError.unavailable("no API key for \(label) (Settings → AI)")
                    }
                    let request = try makeRequest(messages, maxTokens: maxTokens, temperature: temperature, key: key)
                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 4096 { break }
                        }
                        throw LLMError.failed("HTTP \(status)" + (Self.errorMessage(body).map { ": \($0)" } ?? ""))
                    }
                    var event = ""
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                            continue
                        }
                        guard line.hasPrefix("data:") else { continue }
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        switch try parse(event: event, data: data) {
                        case .text(let text): if !text.isEmpty { continuation.yield(text) }
                        case .skip: break
                        case .end:
                            continuation.finish()
                            return
                        }
                    }
                    try Task.checkCancellation()
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: LLMError.failed(error.localizedDescription))
                }
            }
            lock.withLock { tasks[id] = task }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    enum Event: Equatable {
        case text(String), skip, end
    }

    // MARK: For each provider

    func makeRequest(_ messages: [ChatMessage], maxTokens: Int, temperature: Double, key: String) throws -> URLRequest {
        fatalError("a cloud provider builds its own request")
    }

    func parse(event: String, data: String) throws -> Event {
        fatalError("a cloud provider reads its own events")
    }

    /// The `{"error": {"message": …}}` both providers send with a failure.
    static func errorMessage(_ body: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] { return error["message"] as? String }
        return json["error"] as? String
    }

    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// An OpenAI-compatible endpoint (OpenAI, or any server with the same API): `POST {base}/chat/completions` with
/// `stream: true`.
public final class OpenAICompatibleLLM: CloudLLM, @unchecked Sendable {
    public let baseURL: URL

    public init(baseURL: URL, model: String, contextTokens: Int = 32_000, session: URLSession,
                key: @escaping @Sendable () throws -> String?) {
        self.baseURL = baseURL
        super.init(label: "Cloud · \(AIProviderKind.openAI.title) · \(model)", model: model,
                   contextTokens: contextTokens, session: session, key: key)
    }

    override func makeRequest(_ messages: [ChatMessage], maxTokens: Int, temperature: Double,
                              key: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try Self.json([
            "model": model,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
            "max_tokens": maxTokens,
            "temperature": temperature,
            "stream": true,
        ])
        return request
    }

    override func parse(event: String, data: String) throws -> Event {
        if data == "[DONE]" { return .end }
        guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { return .skip }
        if json["error"] != nil {
            throw LLMError.failed(Self.errorMessage(Data(data.utf8)) ?? "the provider sent an error")
        }
        let choice = (json["choices"] as? [[String: Any]])?.first
        let text = (choice?["delta"] as? [String: Any])?["content"] as? String
        return text.map(Event.text) ?? .skip
    }
}

/// Anthropic's Messages API, streamed: `POST /v1/messages` with `stream: true`. System messages go in `system`.
public final class AnthropicLLM: CloudLLM, @unchecked Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2023-06-01"

    public init(model: String, contextTokens: Int = 200_000, session: URLSession,
                key: @escaping @Sendable () throws -> String?) {
        super.init(label: "Cloud · \(AIProviderKind.anthropic.title) · \(model)", model: model,
                   contextTokens: contextTokens, session: session, key: key)
    }

    override func makeRequest(_ messages: [ChatMessage], maxTokens: Int, temperature: Double,
                              key: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        var body: [String: Any] = [
            "model": model,
            "messages": messages.filter { $0.role != .system }.map { ["role": $0.role.rawValue, "content": $0.content] },
            "max_tokens": maxTokens,
            "temperature": temperature,
            "stream": true,
        ]
        let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        if !system.isEmpty { body["system"] = system }
        request.httpBody = try Self.json(body)
        return request
    }

    override func parse(event: String, data: String) throws -> Event {
        guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { return .skip }
        switch json["type"] as? String ?? event {
        case "content_block_delta":
            let delta = json["delta"] as? [String: Any]
            return (delta?["text"] as? String).map(Event.text) ?? .skip
        case "message_stop":
            return .end
        case "error":
            throw LLMError.failed(Self.errorMessage(Data(data.utf8)) ?? "the provider sent an error")
        default:
            return .skip
        }
    }
}
#endif

#if !os(Windows) && !canImport(FoundationNetworking)
import Foundation
import Testing
@testable import NookshawKit

/// Keys held in memory, counting every read: a test sees whether the key was read at all.
final class CountingKeyStore: APIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [AIProviderKind: String]
    private(set) var reads = 0

    init(_ keys: [AIProviderKind: String] = [:]) {
        self.keys = keys
    }

    func key(for provider: AIProviderKind) throws -> String? {
        lock.withLock {
            reads += 1
            return keys[provider]
        }
    }

    func save(_ key: String, for provider: AIProviderKind) throws { lock.withLock { keys[provider] = key } }
    func delete(for provider: AIProviderKind) throws { _ = lock.withLock { keys.removeValue(forKey: provider) } }
}

/// Everything that could reach the network, against `StubURLProtocol` (no real request is ever made): the cloud
/// providers' streaming, errors and cancel; the disclosure and local-only mode sending nothing; and the AI model's
/// download, which fetches nothing until it's started and never keeps a file that fails its checksum.
@Suite(.serialized) struct AINetworkTests {
    static let key = "sk-test-0123456789abcdef"
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawAINet-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
        var text = ""
        for try await piece in stream { text += piece }
        return text
    }

    func openAI(keys: CountingKeyStore = CountingKeyStore([.openAI: key])) -> OpenAICompatibleLLM {
        OpenAICompatibleLLM(baseURL: URL(string: "https://llm.example.test/v1")!, model: "small-model",
                            session: StubURLProtocol.session(), key: { try keys.key(for: .openAI) })
    }

    func anthropic(keys: CountingKeyStore = CountingKeyStore([.anthropic: key])) -> AnthropicLLM {
        AnthropicLLM(model: "claude-test", session: StubURLProtocol.session(), key: { try keys.key(for: .anthropic) })
    }

    static func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
    }

    // MARK: 4.2 Cloud providers

    @Test func openAICompatibleStreamsText() async throws {
        StubURLProtocol.reset { _ in
            .init(pieces: StubURLProtocol.events([
                #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#,
                #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#,
                #"data: {"choices":[{"delta":{"content":"lo [1]"}}]}"#,
                "data: [DONE]",
            ]))
        }
        let llm = openAI()
        let text = try await collect(llm.generate([.system("Be brief."), .user("Hi")], maxTokens: 50, temperature: 0.2))
        #expect(text == "Hello [1]")
        #expect(llm.label == "Cloud · OpenAI-compatible · small-model")
        let request = try #require(StubURLProtocol.requests.first)
        #expect(StubURLProtocol.requests.count == 1)
        #expect(request.url?.absoluteString == "https://llm.example.test/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.key)")
        let body = Self.body(request)
        #expect(body["stream"] as? Bool == true)
        #expect(body["model"] as? String == "small-model")
        #expect(body["max_tokens"] as? Int == 50)
        #expect((body["messages"] as? [[String: String]])?.map { $0["role"] ?? "" } == ["system", "user"])
    }

    @Test func anthropicStreamsText() async throws {
        StubURLProtocol.reset { _ in
            .init(pieces: StubURLProtocol.events([
                "event: message_start\n" + #"data: {"type":"message_start","message":{"id":"msg_1"}}"#,
                "event: content_block_start\n" + #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                "event: content_block_delta\n" + #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Ends 31"}}"#,
                "event: ping\n" + #"data: {"type":"ping"}"#,
                "event: content_block_delta\n" + #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" March [2]"}}"#,
                "event: message_stop\n" + #"data: {"type":"message_stop"}"#,
            ]))
        }
        let llm = anthropic()
        let text = try await collect(llm.generate([.system("Answer from passages."), .user("When?")], maxTokens: 64,
                                                  temperature: 0))
        #expect(text == "Ends 31 March [2]")
        #expect(llm.label == "Cloud · Anthropic · claude-test")
        let request = try #require(StubURLProtocol.requests.first)
        #expect(request.url == AnthropicLLM.endpoint)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == Self.key)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == AnthropicLLM.apiVersion)
        let body = Self.body(request)
        #expect(body["system"] as? String == "Answer from passages.")
        #expect((body["messages"] as? [[String: String]])?.map { $0["role"] ?? "" } == ["user"])
        #expect(body["stream"] as? Bool == true)
    }

    @Test func anHTTPErrorSaysWhatWentWrongButNeverTheKey() async throws {
        StubURLProtocol.reset { _ in
            .init(status: 401, headers: ["Content-Type": "application/json"],
                  pieces: [Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)])
        }
        do {
            _ = try await collect(anthropic().generate([.user("Hi")], maxTokens: 10, temperature: 0))
            Issue.record("a 401 should fail")
        } catch let error as LLMError {
            #expect(error == .failed("HTTP 401: invalid x-api-key"))
            #expect(!"\(error)".contains(Self.key))
        }
    }

    @Test func anErrorEventMidStreamEndsTheAnswer() async throws {
        StubURLProtocol.reset { _ in
            .init(pieces: StubURLProtocol.events([
                #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Par"}}"#,
                #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#,
            ]))
        }
        var got = ""
        do {
            for try await piece in anthropic().generate([.user("Hi")], maxTokens: 10, temperature: 0) { got += piece }
            Issue.record("an error event should fail the stream")
        } catch let error as LLMError {
            #expect(error == .failed("Overloaded"))
        }
        #expect(got == "Par")
    }

    @Test func noKeyMeansNoRequest() async throws {
        StubURLProtocol.reset()
        do {
            _ = try await collect(openAI(keys: CountingKeyStore()).generate([.user("Hi")], maxTokens: 10,
                                                                            temperature: 0))
            Issue.record("no key should fail")
        } catch let error as LLMError {
            if case .unavailable = error {} else { Issue.record("got \(error)") }
        }
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test func cancelStopsTheStreamPromptly() async throws {
        // The first piece at once, then one every 2 s: cancel after the first must not wait for the rest.
        StubURLProtocol.reset { _ in
            .init(pieces: StubURLProtocol.events((1...5).map { #"data: {"choices":[{"delta":{"content":"w\#($0) "}}]}"# }),
                  pause: 2)
        }
        let llm = openAI()
        let started = Date()
        var got = ""
        do {
            for try await piece in llm.generate([.user("Hi")], maxTokens: 50, temperature: 0) {
                got += piece
                llm.cancel()
            }
            Issue.record("cancel should end the stream with CancellationError")
        } catch is CancellationError {}
        #expect(got == "w1 ")
        #expect(Date().timeIntervalSince(started) < 1.5)
    }

    @Test func droppingTheStreamCancelsTheRequest() async throws {
        StubURLProtocol.reset { _ in
            .init(pieces: StubURLProtocol.events((1...5).map { #"data: {"choices":[{"delta":{"content":"w\#($0) "}}]}"# }),
                  pause: 2)
        }
        let llm = openAI()
        let started = Date()
        let task = Task {
            var got = ""
            for try await piece in llm.generate([.user("Hi")], maxTokens: 50, temperature: 0) { got += piece }
            return got
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        _ = await task.result
        #expect(Date().timeIntervalSince(started) < 1.5)
    }

    // MARK: 4.3 Disclosure, and local-only mode

    func providers(_ config: AIConfig, keys: CountingKeyStore, local: FakeLLM? = nil,
                   sessions: Counter) -> AIProviders {
        AIProviders(config: config, keys: keys, makeLocal: { local }, makeSession: {
            sessions.add()
            return StubURLProtocol.session()
        })
    }

    @Test func decliningTheDisclosureSendsNothing() async throws {
        StubURLProtocol.reset { _ in .init(pieces: StubURLProtocol.events([#"data: {"type":"message_stop"}"#])) }
        var config = AIConfig()
        config.enabled = true
        config.provider = .anthropic
        config.anthropicModel = "claude-test"
        let keys = CountingKeyStore([.anthropic: Self.key])
        let sessions = Counter()
        let providers = providers(config, keys: keys, sessions: sessions)
        let shown = Box<AIDisclosure>()
        await #expect(throws: AIError.declined) {
            _ = try await providers.prepare(items: ["lease.pdf", "notes.txt"]) { disclosure in
                shown.value = disclosure
                return false
            }
        }
        #expect(shown.value?.provider == "Cloud · Anthropic · claude-test")
        #expect(shown.value?.items == ["lease.pdf", "notes.txt"])
        #expect(shown.value?.message.contains("leaves your Mac") == true)
        #expect(StubURLProtocol.requests.isEmpty)
        #expect(keys.reads == 0)   // the key isn't even read

        // Confirmed, it goes: one request, and the key read once for it.
        let llm = try await providers.prepare(items: ["lease.pdf"]) { _ in true }
        _ = try await collect(llm.generate([.user("When?")], maxTokens: 10, temperature: 0))
        #expect(StubURLProtocol.requests.count == 1)
        #expect(keys.reads == 1)
    }

    @Test func aBatchDisclosureGivesTheCount() async throws {
        StubURLProtocol.reset()
        var config = AIConfig()
        config.enabled = true
        config.provider = .openAI
        config.openAIModel = "small-model"
        let providers = providers(config, keys: CountingKeyStore(), sessions: Counter())
        let shown = Box<AIDisclosure>()
        await #expect(throws: AIError.declined) {
            _ = try await providers.prepare(items: [], batchCount: 200) { shown.value = $0; return false }
        }
        #expect(shown.value?.batchCount == 200)
        #expect(shown.value?.message.contains("200 items") == true)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    /// Local only (AI on, no cloud provider): ask, check, summarize, categorize and rename, every eval case, then a
    /// categorize batch over every fixture file, make no URL request, create no session, and never read a key; and
    /// there's no disclosure to answer.
    @Test func localOnlyModeMakesNoURLRequests() async throws {
        StubURLProtocol.reset()
        let fixtureFolder = LLMEvalTests.fixtureFolder
        let fixture = try LLMEval.load(fixtureFolder)
        var config = AIConfig()
        config.enabled = true
        #expect(config.provider == .local)
        let keys = CountingKeyStore([.openAI: Self.key, .anthropic: Self.key])
        let sessions = Counter()
        let providers = providers(config, keys: keys, local: LLMEval.oracle(fixture, folder: fixtureFolder),
                                  sessions: sessions)
        let llm = try await providers.prepare(items: ["lease.txt"]) { _ in
            Issue.record("local requests have no disclosure")
            return false
        }
        let report = try await LLMEval.run(fixture, folder: fixtureFolder, provider: llm)
        #expect(report.passed == fixture.cases.count)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixtureFolder.appendingPathComponent("files").path)
        for name in files.sorted() {
            let text = try LLMEval.text(name, in: fixtureFolder)
            let prompt = PromptBuilder.categorize(fileName: name, text: text, categories: fixture.categories)
            _ = try await collect(llm.generate(prompt.messages, maxTokens: prompt.maxTokens,
                                               temperature: prompt.temperature))
        }
        #expect(StubURLProtocol.requests.isEmpty)
        #expect(sessions.value == 0)
        #expect(keys.reads == 0)
    }

    // MARK: 2.3 The AI model's download

    /// A small stand-in for the AI model's file, served by the stub.
    func smallModel(_ content: Data) throws -> ModelFiles.File {
        let hashed = folder.appendingPathComponent("expected")
        try content.write(to: hashed)
        defer { try? FileManager.default.removeItem(at: hashed) }
        return ModelFiles.File(name: "small-ai.gguf", bytes: Int64(content.count), sha256: try ModelFiles.sha256(of: hashed),
                               repository: "test/small-ai", revision: "abc123")
    }

    func fetch(_ file: ModelFiles.File, start: Bool = true) async -> (FileFetcher, FileFetcher.Outcome?) {
        let outcome = Box<FileFetcher.Outcome>()
        let done = DispatchSemaphore(value: 0)
        let fetcher = FileFetcher(file: file, folder: folder, progress: { _ in }, waiting: {}, done: {
            outcome.value = $0
            done.signal()
        }, configuration: StubURLProtocol.configuration)
        guard start else { return (fetcher, nil) }
        fetcher.start()
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = done.wait(timeout: .now() + 10)
                continuation.resume()
            }
        }
        return (fetcher, outcome.value)
    }

    @Test func theAIModelIsFetchedOnlyWhenStarted() async throws {
        let content = Data((0..<4096).map { UInt8($0 % 251) })
        StubURLProtocol.reset { _ in .init(headers: ["Content-Type": "application/octet-stream"], pieces: [content]) }
        let file = try smallModel(content)
        // Made, looked at, but not started: nothing goes out.
        let (_, none) = await fetch(file, start: false)
        #expect(none == nil)
        _ = ModelFiles.ai.missing(in: folder)
        _ = ModelFiles.ai.isInstalled(in: folder)
        #expect(StubURLProtocol.requests.isEmpty)
        // Started: one request, for the pinned file, and a checked file under its name.
        let (_, outcome) = await fetch(file)
        #expect(StubURLProtocol.requests.map(\.url) == [file.url])
        #expect(file.url.absoluteString == "https://huggingface.co/test/small-ai/resolve/abc123/small-ai.gguf")
        guard case .downloaded(let partial) = outcome else {
            Issue.record("got \(String(describing: outcome))")
            return
        }
        #expect(ModelFiles.install(partial, as: file, in: folder))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file.name).path))
    }

    @Test func aDownloadWithABadChecksumIsRejected() async throws {
        let content = Data((0..<4096).map { UInt8($0 % 251) })
        var damaged = content
        damaged[100] ^= 0xFF   // the right size, the wrong bytes
        let served = damaged
        StubURLProtocol.reset { _ in .init(headers: ["Content-Type": "application/octet-stream"], pieces: [served]) }
        let file = try smallModel(content)
        let (_, outcome) = await fetch(file)
        guard case .downloaded(let partial) = outcome else {
            Issue.record("got \(String(describing: outcome))")
            return
        }
        #expect(!ModelFiles.install(partial, as: file, in: folder))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(file.name).path))
        #expect(!FileManager.default.fileExists(atPath: partial.path))   // deleted, so the next try starts over
        #expect(file.url.host == "huggingface.co" && StubURLProtocol.requests.count == 1)   // the stub, not the network
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif

import Foundation

/// How to start the local model's helper (`nook generate-worker`, see its protocol there).
public struct LocalLLMConfig: Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String] = [:]
    /// Where the helper's stderr goes (llama.cpp's warnings); nowhere when nil.
    public var log: URL?
    /// The helper exits this long after its last request ends (`aiIdleSeconds`): a 3–4B model holds a few GB, so it's
    /// shorter than the query encoder's 600 s.
    public var idleSeconds: TimeInterval = 120
    /// How long the model may take to load before the request fails.
    public var startSeconds: TimeInterval = 120
    public var qos: QualityOfService = .userInitiated
    /// What `contextTokens` says before the helper has reported its own.
    public var contextTokens = 8192

    public init(executable: URL, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }

    /// The bundled helper with the model file.
    public static func helper(_ executable: URL, model: URL) -> LocalLLMConfig {
        LocalLLMConfig(executable: executable, arguments: ["generate-worker", model.path])
    }
}

/// The local model, in a helper process that starts on the first request and exits when it has been idle for
/// `idleSeconds`, so it holds no memory and makes no heat while nobody is asking. Creating a `LocalLLM` starts nothing.
/// `stop()` ends it at once (AI turned off, app quitting); the next request starts it again.
///
/// Requests go one per line and the helper runs them in order; replies are matched to them by id on a reader thread.
public final class LocalLLM: LLMProvider, @unchecked Sendable {
    public let label: String
    private let config: LocalLLMConfig
    private let lock = NSLock()
    private let starter = DispatchQueue(label: "nook.local-llm")   // one start at a time
    private var process: Process?
    private var input: FileHandle?
    private var handlers: [Int: @Sendable (Reply) -> Bool] = [:]   // true: that was the request's last reply
    private var nextID = 1
    private var pending = Set<Int>()                     // handed to `starter`, not sent yet (it may be loading the model)
    private var dropped = Set<Int>()                     // pending ones cancelled before they were sent
    private var loading: Process?                        // the helper while it loads the model, for `stop()` to end
    private var idleTime: TimeInterval
    private var run = 0                                  // which helper the state above belongs to
    private var idle: DispatchWorkItem?
    private var reportedContext: Int?

    struct Reply: Decodable, Sendable {
        struct Info: Decodable, Sendable {
            let model: String?
            let contextTokens: Int?
        }

        let id: Int?
        let ready: Bool?
        let ok: Bool?
        let token: String?
        let done: Bool?
        let error: String?
        let counts: [Int]?
        let stats: GenerationStats?
        let info: Info?
        /// Not from the helper: why it couldn't start, or stopped.
        var problem: LLMError? = nil

        enum CodingKeys: String, CodingKey {
            case id, ready, ok, token, done, error, counts, stats, info
        }

        static func failed(_ problem: LLMError) -> Reply {
            Reply(id: nil, ready: nil, ok: false, token: nil, done: nil, error: problem.description, counts: nil,
                  stats: nil, info: nil, problem: problem)
        }
    }

    private struct Request: Encodable, Sendable {
        let id: Int
        let op: String
        var messages: [ChatMessage]? = nil
        var maxTokens: Int? = nil
        var temperature: Double? = nil
        var texts: [String]? = nil
        /// A batch's request: the helper runs it at utility QoS, not the interactive one.
        var batch: Bool? = nil
    }

    public init(_ config: LocalLLMConfig, label: String) {
        self.config = config
        self.label = label
        idleTime = config.idleSeconds
    }

    deinit { shutDown() }

    public var contextTokens: Int { lock.withLock { reportedContext ?? config.contextTokens } }

    /// How long the helper stays after its last request: a new idle time (Settings → AI) counts from the next request
    /// that ends, without restarting the helper or cutting off what is running.
    public var idleSeconds: TimeInterval {
        get { lock.withLock { idleTime } }
        set { lock.withLock { idleTime = newValue } }
    }

    /// The helper is up (it may be loading the model).
    public var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }

    /// The helper's process id while it runs, for tests.
    var helperID: Int32? { lock.withLock { process.flatMap { $0.isRunning ? $0.processIdentifier : nil } } }

    // MARK: LLMProvider

    public func generate(_ messages: [ChatMessage], maxTokens: Int,
                         temperature: Double) -> AsyncThrowingStream<String, Error> {
        generate(messages, maxTokens: maxTokens, temperature: temperature, batch: false)
    }

    /// This model for a batch the user started (categorize): the same helper, with its answers generated at utility
    /// QoS so a long batch gives way to whatever else the Mac is doing.
    public var forBatch: any LLMProvider { BatchLocalLLM(self) }

    func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double,
                  batch: Bool) -> AsyncThrowingStream<String, Error> {
        let id = takeID()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.cancel(id) }
            }
            let request = Request(id: id, op: "generate", messages: messages, maxTokens: maxTokens,
                                  temperature: temperature, batch: batch ? true : nil)
            self.send(request) { reply in
                if let token = reply.token {
                    continuation.yield(token)
                    return false
                }
                if reply.done == true {
                    if reply.stats?.stopped == "cancelled" {
                        continuation.finish(throwing: CancellationError())
                    } else {
                        continuation.finish()
                    }
                } else {
                    continuation.finish(throwing: Self.failure(reply))
                }
                return true
            }
        }
    }

    public func countTokens(_ text: String) async throws -> Int {
        try await countTokens([text]).first ?? 0
    }

    /// Tokens in each text, in one round trip (the chunker counts many passages at once).
    public func countTokens(_ texts: [String]) async throws -> [Int] {
        let id = takeID()
        return try await withCheckedThrowingContinuation { continuation in
            send(Request(id: id, op: "tokenize", texts: texts)) { reply in
                if let counts = reply.counts, counts.count == texts.count {
                    continuation.resume(returning: counts)
                } else {
                    continuation.resume(throwing: Self.failure(reply))
                }
                return true
            }
        }
    }

    /// Stops every request in flight, including those still waiting for the model to load; the helper stays for the
    /// idle time.
    public func cancel() {
        let ids = lock.withLock { Array(handlers.keys) + Array(pending) }
        ids.forEach(cancel)
    }

    /// Ends the helper now: requests in flight are cancelled and their streams end. Safe to call when it isn't running.
    /// A model that is still loading is ended rather than waited for (it can take seconds from a cold disk), and the
    /// requests waiting for it are dropped, so they can't start the helper again. Still blocks for the helper's quit
    /// (up to 3 s): callers on the main thread run it elsewhere (`AIProviders`).
    public func stop() {
        let loading = lock.withLock { () -> Process? in
            dropped.formUnion(pending)
            return self.loading
        }
        if let loading, loading.isRunning { loading.terminate() }
        starter.sync { shutDown() }
    }

    private func shutDown() {
        let (process, input) = lock.withLock { () -> (Process?, FileHandle?) in
            idle?.cancel()
            idle = nil
            return (self.process, self.input)
        }
        guard let process, process.isRunning else {
            clear(run: nil, why: CancellationError())
            return
        }
        cancel()
        write(input, Request(id: 0, op: "quit"))
        try? input?.close()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate() }
        clear(run: nil, why: CancellationError())
    }

    // MARK: The helper

    private func takeID() -> Int {
        lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
    }

    private func cancel(_ id: Int) {
        let input = lock.withLock { () -> FileHandle? in
            guard handlers[id] != nil else {
                // Not sent yet: `send` answers it as cancelled instead of sending it. Already over: nothing to do.
                if pending.contains(id) { dropped.insert(id) }
                return nil
            }
            return self.input
        }
        write(input, Request(id: id, op: "cancel"))
    }

    /// Starts the helper if needed, then sends `request`; `handle` gets its replies (or a made-up failure reply if the
    /// helper can't start or dies).
    private func send(_ request: Request, handle: @escaping @Sendable (Reply) -> Bool) {
        let cancelled = Reply(id: request.id, ready: nil, ok: nil, token: nil, done: true, error: nil, counts: nil,
                              stats: GenerationStats(stopped: "cancelled", promptTokens: 0, tokens: 0, seconds: 0),
                              info: nil)
        _ = lock.withLock { pending.insert(request.id) }
        starter.async { [self] in
            if lock.withLock({ () -> Bool in
                guard dropped.remove(request.id) != nil else { return false }
                pending.remove(request.id)
                return true
            }) {
                _ = handle(cancelled)
                return
            }
            do {
                try startIfNeeded()
            } catch {
                // Ended by `stop()` while it loaded: that was a cancel, not a failure.
                let wasDropped = lock.withLock { () -> Bool in
                    pending.remove(request.id)
                    return dropped.remove(request.id) != nil
                }
                _ = handle(wasDropped ? cancelled : .failed(error as? LLMError ?? .unavailable("\(error)")))
                return
            }
            // Checked again after the load, under the same lock that registers the handler: a cancel during the load
            // (Stop, a closed window, a terminal that went away) must not send the request, or the model would
            // generate the whole answer for nobody.
            let (send, input) = lock.withLock { () -> (Bool, FileHandle?) in
                pending.remove(request.id)
                if dropped.remove(request.id) != nil { return (false, nil) }
                idle?.cancel()
                idle = nil
                handlers[request.id] = handle
                return (true, self.input)
            }
            guard send else {
                _ = handle(cancelled)
                startIdleCountdown()
                return
            }
            write(input, request)
        }
    }

    private func write(_ input: FileHandle?, _ request: Request) {
        guard let input else { return }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let line = try? encoder.encode(request) else { return }
        lock.withLock { try? input.write(contentsOf: line + [0x0A]) }
    }

    /// On `starter`. Waits for the helper's ready line.
    private func startIfNeeded() throws {
        if isRunning { return }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = config.executable
        process.arguments = config.arguments
        process.environment = ProcessInfo.processInfo.environment.merging(config.environment) { $1 }
        process.qualityOfService = config.qos
        process.standardInput = input
        process.standardOutput = output
        if let log = config.log {
            if !FileManager.default.fileExists(atPath: log.path) {
                FileManager.default.createFile(atPath: log.path, contents: nil)
            }
            let file = try FileHandle(forWritingTo: log)
            file.seekToEndOfFile()
            process.standardError = file
        } else {
            process.standardError = FileHandle.nullDevice
        }
        let run = lock.withLock {
            self.run += 1
            return self.run
        }
        process.terminationHandler = { [weak self] _ in
            self?.clear(run: run, why: LLMError.failed("the model helper stopped"))
        }
        let ready = ReadyLine()
        try process.run()
        lock.withLock {
            self.process = process
            self.input = input.fileHandleForWriting
            loading = process
        }
        defer { lock.withLock { loading = nil } }
        let reader = Thread { [weak self] in self?.read(output.fileHandleForReading, run: run, ready: ready) }
        reader.name = "nook.local-llm.reader"
        reader.start()
        guard let reply = ready.wait(seconds: config.startSeconds), reply.ready == true else {
            let why = LLMError.unavailable(ready.wait(seconds: 0)?.error
                                           ?? "the model didn't load within \(Int(config.startSeconds)) s")
            if process.isRunning { process.terminate() }
            clear(run: run, why: why)
            throw why
        }
        lock.withLock { reportedContext = reply.info?.contextTokens ?? reportedContext }
    }

    private func read(_ output: FileHandle, run: Int, ready: ReadyLine) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var buffer = Data()
        while true {
            let chunk = output.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard !line.isEmpty, let reply = try? decoder.decode(Reply.self, from: line) else { continue }
                if reply.ready != nil {
                    ready.set(reply)
                    continue
                }
                guard let id = reply.id else { continue }
                let handle = lock.withLock { self.run == run ? handlers[id] : nil }
                if let handle, handle(reply) { finished(id, run: run) }
            }
        }
        ready.set(Reply(id: nil, ready: false, ok: nil, token: nil, done: nil, error: "the model helper exited",
                        counts: nil, stats: nil, info: nil))
        clear(run: run, why: LLMError.failed("the model helper stopped"))
    }

    /// A request is over: when it was the last one, the idle countdown starts.
    private func finished(_ id: Int, run: Int) {
        lock.withLock {
            handlers[id] = nil
            guard self.run == run else { return }
            scheduleIdle()
        }
    }

    /// A request was dropped after the model loaded for it: the helper must still go when idle.
    private func startIdleCountdown() {
        lock.withLock { scheduleIdle() }
    }

    /// Under `lock`.
    private func scheduleIdle() {
        guard handlers.isEmpty, process != nil else { return }
        idle?.cancel()
        let run = self.run
        let item = DispatchWorkItem { [weak self] in self?.idleExpired(run: run) }
        idle = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + idleTime, execute: item)
    }

    private func idleExpired(run: Int) {
        let stillIdle = lock.withLock { self.run == run && handlers.isEmpty && idle?.isCancelled == false }
        // Through `starter`, so it can't cut off a request that is starting right now.
        if stillIdle { starter.async { [self] in if lock.withLock({ handlers.isEmpty }) { shutDown() } } }
    }

    /// The helper is gone (`run`, or whichever is current when nil): whoever still waits gets `why`.
    private func clear(run: Int?, why: Error) {
        let waiting = lock.withLock { () -> [@Sendable (Reply) -> Bool] in
            guard run == nil || run == self.run else { return [] }
            let waiting = Array(handlers.values)
            handlers = [:]
            process = nil
            input = nil
            idle?.cancel()
            idle = nil
            return waiting
        }
        let reply = Reply.failed(why as? LLMError ?? .failed("\(why)"))
        for handle in waiting {
            if why is CancellationError {
                _ = handle(Reply(id: nil, ready: nil, ok: nil, token: nil, done: true, error: nil, counts: nil,
                                 stats: GenerationStats(stopped: "cancelled", promptTokens: 0, tokens: 0, seconds: 0),
                                 info: nil))
            } else {
                _ = handle(reply)
            }
        }
    }

    private static func failure(_ reply: Reply) -> Error {
        if reply.stats?.stopped == "cancelled" { return CancellationError() }
        return reply.problem ?? LLMError.failed(reply.error ?? "no answer")
    }

    /// The helper's first line, waited for by the start.
    private final class ReadyLine: @unchecked Sendable {
        private let signal = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var reply: Reply?

        func set(_ reply: Reply) {
            let first = lock.withLock { () -> Bool in
                guard self.reply == nil else { return false }
                self.reply = reply
                return true
            }
            if first { signal.signal() }
        }

        func wait(seconds: TimeInterval) -> Reply? {
            if let reply = lock.withLock({ reply }) { return reply }
            guard signal.wait(timeout: .now() + seconds) == .success else { return nil }
            return lock.withLock { reply }
        }
    }
}

/// `LocalLLM.forBatch`: its requests are marked as a batch's.
private final class BatchLocalLLM: LLMProvider, @unchecked Sendable {
    private let local: LocalLLM

    init(_ local: LocalLLM) { self.local = local }

    var label: String { local.label }
    var contextTokens: Int { local.contextTokens }
    func countTokens(_ text: String) async throws -> Int { try await local.countTokens(text) }
    func cancel() { local.cancel() }

    func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double) -> AsyncThrowingStream<String, Error> {
        local.generate(messages, maxTokens: maxTokens, temperature: temperature, batch: true)
    }
}

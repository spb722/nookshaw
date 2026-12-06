import NookshawKit
import Foundation
import LlamaRuntime

/// `nook generate-worker [model.gguf]`: the AI actions' local model on llama.cpp as a process, started by the app
/// for a request the user made and stopped when it has been idle a while (`LocalLLM`), so the model's memory (a few GB)
/// goes back to the system. The model is the argument, else $NOOKSHAW_LLM_MODEL; $NOOKSHAW_LLM_CONTEXT sets the context
/// (default 8192 tokens). llama.cpp's warnings go to stderr.
///
/// JSON lines, one each way. First `{"ready":true,"info":{...}}` (or `{"ready":false,"error":...}` and exit 1), then:
///   {"id":1,"op":"generate","messages":[{"role":"user","content":"…"}],"max_tokens":512,"temperature":0.2}
///       → {"id":1,"token":"…"} … then {"id":1,"done":true,"stats":{"stopped":"end|length|cancelled",…}}
///       (`"batch":true` runs it at utility QoS: a categorize batch, which shouldn't compete with the user's work)
///   {"id":1,"op":"cancel"}                  stops request 1 after its current token (or before it starts)
///   {"id":2,"op":"tokenize","texts":["…"]}  → {"id":2,"ok":true,"counts":[n]}
///   {"id":3,"op":"info"} · {"op":"quit"}
/// A failed request answers `{"id":…,"ok":false,"error":"…"}`. Requests run one at a time, in order; stdin is read
/// meanwhile so a cancel arrives while an answer is streaming. Quit (or the end of stdin) comes after what was sent.
func generateWorker(_ args: Arguments) -> Int32 {
    ParentWatch.start()   // an app's helper goes when the app does
    let environment = ProcessInfo.processInfo.environment
    guard let path = args.positional.first ?? environment["NOOKSHAW_LLM_MODEL"], !path.isEmpty else {
        GenerateOutput.emit(["ready": false, "error": "no AI model: pass the .gguf file "
                             + "(nook generate-worker <model.gguf>) or set NOOKSHAW_LLM_MODEL"])
        return 1
    }
    let generator: LlamaGenerator
    do {
        let context = environment["NOOKSHAW_LLM_CONTEXT"].flatMap(Int.init) ?? 8192
        generator = try LlamaGenerator(model: Arguments.folderURL(path), contextTokens: context)
    } catch {
        GenerateOutput.emit(["ready": false, "error": "\(error)"])
        return 1
    }
    let info: [String: Any] = ["model": generator.modelName, "context_tokens": generator.contextTokens,
                               "load_seconds": generator.loadSeconds, "runtime": "llama.cpp-\(LlamaEmbedder.buildTag)"]
    GenerateOutput.emit(["ready": true, "info": info])

    let requests = GenerateRequests(generator)
    // No QoS of its own: each request brings one (interactive, or utility for a batch's).
    let work = DispatchQueue(label: "nook.generate")
    let finished = DispatchSemaphore(value: 0)
    while let line = readLine() {
        guard let data = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
        let id: Any = request["id"] ?? NSNull()
        switch request["op"] as? String {
        case "cancel":
            requests.cancel(id)
        case "quit":
            // After the requests already sent (a piped file of them, say); the app cancels its own first.
            work.async { finished.signal() }
            finished.wait()
            GenerateOutput.emit(["id": id, "ok": true])
            generator.close()
            return 0
        case "info":
            GenerateOutput.emit(["id": id, "ok": true, "info": info])
        default:
            requests.queued(id)
            let qos: DispatchQoS = request["batch"] as? Bool == true ? .utility : .userInitiated
            work.async(qos: qos, flags: .enforceQoS) { requests.run(data) }
        }
    }
    // stdin closed: what was sent still runs (a piped file); an app that died took this helper with it (ParentWatch).
    work.async { finished.signal() }
    finished.wait()
    generator.close()
    return 0
}

/// Lines to stdout from both the reader and the generating thread, never interleaved.
enum GenerateOutput {
    private static let lock = NSLock()

    static func emit(_ fields: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        lock.withLock { try? FileHandle.standardOutput.write(contentsOf: data + [0x0A]) }
    }
}

/// Which request is running and which were cancelled before their turn came.
final class GenerateRequests: @unchecked Sendable {
    private let generator: LlamaGenerator
    private let lock = NSLock()
    private var running: String?
    private var waiting = Set<String>()
    private var cancelled = Set<String>()

    init(_ generator: LlamaGenerator) { self.generator = generator }

    private static func key(_ id: Any) -> String { "\(id)" }

    func queued(_ id: Any) {
        _ = lock.withLock { waiting.insert(Self.key(id)) }
    }

    func cancel(_ id: Any) {
        let key = Self.key(id)
        lock.withLock {
            guard running == key || waiting.contains(key) else { return }
            cancelled.insert(key)
            if running == key { generator.cancel() }
        }
    }

    private func isCancelled(_ key: String) -> Bool { lock.withLock { cancelled.contains(key) } }

    /// Runs one request line (re-read here: what crosses threads is the line, not its parsed form).
    func run(_ line: Data) {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let id: Any = request["id"] ?? NSNull()
        let key = Self.key(id)
        let skip = lock.withLock {
            waiting.remove(key)
            running = key
            return cancelled.contains(key)
        }
        defer {
            lock.withLock {
                running = nil
                cancelled.remove(key)
            }
        }
        do {
            switch request["op"] as? String {
            case "generate":
                if skip {
                    GenerateOutput.emit(["id": id, "done": true, "stats": Self.fields(
                        GenerationStats(stopped: "cancelled", promptTokens: 0, tokens: 0, seconds: 0))])
                    return
                }
                let messages = try Self.messages(request["messages"])
                let stats = try generator.generate(messages, maxTokens: request["max_tokens"] as? Int ?? 512,
                                                   temperature: request["temperature"] as? Double ?? 0.2) { text in
                    // Also catches a cancel that came as the request started, before the generator was listening.
                    guard !isCancelled(key) else { return false }
                    GenerateOutput.emit(["id": id, "token": text])
                    return true
                }
                GenerateOutput.emit(["id": id, "done": true, "stats": Self.fields(stats)])
            case "tokenize":
                let texts = request["texts"] as? [String] ?? []
                GenerateOutput.emit(["id": id, "ok": true, "counts": texts.map(generator.countTokens)])
            case let op:
                throw CLIError("unknown op \(op ?? "(none)")")
            }
        } catch {
            GenerateOutput.emit(["id": id, "ok": false, "error": String("\(error)".prefix(500))])
        }
    }

    private static func messages(_ value: Any?) throws -> [ChatMessage] {
        guard let list = value as? [[String: Any]], !list.isEmpty else { throw CLIError("generate needs messages") }
        return try list.map { item in
            guard let role = (item["role"] as? String).flatMap(ChatMessage.Role.init(rawValue:)),
                  let content = item["content"] as? String else {
                throw CLIError("a message needs a role (system, user, assistant) and content")
            }
            return ChatMessage(role, content)
        }
    }

    private static func fields(_ stats: GenerationStats) -> [String: Any] {
        ["stopped": stats.stopped, "prompt_tokens": stats.promptTokens, "tokens": stats.tokens,
         "seconds": stats.seconds, "tokens_per_second": (stats.tokensPerSecond * 10).rounded() / 10]
    }
}

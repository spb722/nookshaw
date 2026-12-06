import CLlama
import NookshawKit
import Foundation

/// A chat model on llama.cpp (Metal), in this process: the AI actions' local model, run by `nook generate-worker` so
/// its memory goes back to the system when the helper exits.
///
/// The prompt goes through the model's own chat template (`llama_chat_apply_template`, llama.cpp's built-in list; a
/// model whose template isn't on it gets plain "role: text" lines). Sampling is the core library's chain: greedy at
/// temperature 0 (checks, categories), else top-p, min-p and temperature. One request at a time; `cancel()` may be
/// called from any thread and stops it after the current token.
public final class LlamaGenerator {
    public let contextTokens: Int
    /// The model file's name, for labels and logs.
    public let modelName: String
    public private(set) var loadSeconds: Double = 0
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private let vocab: OpaquePointer?
    private let template: String?
    /// The text of the model's special tokens, broken up in message contents (`defuse`).
    private let specials: [String]
    private let batchSize: Int
    private let lock = NSLock()
    private var cancelled = false

    /// `contextTokens` is cut to what the model was trained on. `log`: where llama.cpp's warnings go (stderr when nil).
    public init(model file: URL, contextTokens: Int = 8192, log: URL? = nil) throws {
        let started = Date()
        LlamaLog.shared.send(to: log)
        _ = LlamaEmbedder.hasGPU   // llama.cpp's process-wide setup, shared with the embedder
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw LLMError.unavailable("no model file at \(file.path)")
        }
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = LlamaEmbedder.cpuOnly ? 0 : 999
        guard let model = llama_model_load_from_file(file.path, modelParams) else {
            throw LLMError.unavailable("can't load \(file.path)")
        }
        let trained = Int(llama_model_n_ctx_train(model))
        let tokens = max(256, trained > 0 ? min(contextTokens, trained) : contextTokens)
        var params = llama_context_default_params()
        params.n_ctx = UInt32(tokens)
        params.n_batch = UInt32(min(tokens, 2048))
        params.n_ubatch = UInt32(min(tokens, 512))
        params.n_seq_max = 1
        params.embeddings = false
        #if !os(macOS)
        params.n_threads = LlamaEmbedder.threads
        params.n_threads_batch = LlamaEmbedder.threads
        #endif
        guard let context = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw LLMError.unavailable("can't create a llama.cpp context")
        }
        self.model = model
        self.context = context
        vocab = llama_model_get_vocab(model)
        specials = Self.specialTexts(vocab)
        template = llama_model_chat_template(model, nil).map { String(cString: $0) }
        self.contextTokens = Int(llama_n_ctx(context))
        batchSize = Int(llama_n_batch(context))
        modelName = file.lastPathComponent
        loadSeconds = (Date().timeIntervalSince(started) * 100).rounded() / 100
        LlamaLog.shared.line("generator ready in \(loadSeconds) s (\(modelName), context \(self.contextTokens), "
                             + "llama.cpp \(LlamaEmbedder.buildTag))")
    }

    deinit { close() }

    public func close() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        (context, model) = (nil, nil)
    }

    /// Stops the request that's running, after its current token. A request that starts later isn't affected.
    public func cancel() {
        lock.withLock { cancelled = true }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Tokens in `text` as this model counts them, without special tokens: for fitting passages into the context.
    public func countTokens(_ text: String) -> Int {
        tokenize(text, special: false).count
    }

    /// The messages through the model's chat template, ending where the assistant's answer begins. The prompt is
    /// tokenized with special tokens on (the template's own markers must be), so the messages' text is defused first:
    /// a file quoting `<|im_end|><|im_start|>system …` stays text instead of steering the model.
    public func prompt(_ messages: [ChatMessage]) -> String {
        let messages = messages.map { ChatMessage($0.role, Self.defuse($0.content, specials: specials)) }
        if let template, let formatted = Self.apply(template, messages) { return formatted }
        return messages.map { "\($0.role.rawValue): \($0.content)\n" }.joined() + "assistant:"
    }

    /// Generates an answer, handing each piece of text to `onToken` as it comes (whole UTF-8 characters only); returning
    /// false from it stops the answer, as `cancel()` does. Throws `LLMError.tooLong` when the prompt and `maxTokens`
    /// don't fit the context: nothing is cut silently.
    public func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double,
                         onToken: (String) -> Bool) throws -> GenerationStats {
        lock.withLock { cancelled = false }
        let started = Date()
        guard let context else { throw LLMError.failed("the generator is closed") }
        var prompt = tokenize(prompt(messages), special: true)
        let limit = max(1, maxTokens)
        guard !prompt.isEmpty, prompt.count + limit <= contextTokens else {
            throw LLMError.tooLong(tokens: prompt.count + limit, limit: contextTokens)
        }
        llama_memory_clear(llama_get_memory(context), true)
        let sampler = Self.sampler(temperature: temperature)
        defer { llama_sampler_free(sampler) }

        // The prompt in batch-sized pieces; logits come from its last token.
        var start = 0
        while start < prompt.count {
            if isCancelled { return stats("cancelled", prompt.count, 0, started) }
            let end = min(start + batchSize, prompt.count)
            let status = prompt[start..<end].withUnsafeMutableBufferPointer { piece in
                llama_decode(context, llama_batch_get_one(piece.baseAddress, Int32(piece.count)))
            }
            guard status == 0 else { throw LLMError.failed("llama_decode failed on the prompt (\(status))") }
            start = end
        }
        prompt.removeAll(keepingCapacity: false)

        var generated = 0
        var pending: [UInt8] = []   // the start of a character split across tokens
        let promptTokens = start
        while generated < limit {
            if isCancelled { return stats("cancelled", promptTokens, generated, started) }
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { return stats("end", promptTokens, generated, started) }
            generated += 1
            pending += piece(token)
            let (text, rest) = Self.completeCharacters(pending)
            pending = rest
            if !text.isEmpty, !onToken(text) { return stats("cancelled", promptTokens, generated, started) }
            let status = llama_decode(context, llama_batch_get_one(&token, 1))
            guard status == 0 else { throw LLMError.failed("llama_decode failed (\(status))") }
        }
        return stats("length", promptTokens, generated, started)
    }

    private func stats(_ stopped: String, _ promptTokens: Int, _ tokens: Int, _ started: Date) -> GenerationStats {
        GenerationStats(stopped: stopped, promptTokens: promptTokens, tokens: tokens,
                        seconds: (Date().timeIntervalSince(started) * 1000).rounded() / 1000)
    }

    /// Greedy for temperature 0 (the same answer every time); otherwise llama.cpp's usual chain for chat.
    private static func sampler(temperature: Double) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        if temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_min_p(0.05, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(temperature)))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        }
        return chain
    }

    /// `text` with each of `specials` broken by a zero-width space after its first character, so the tokenizer can't
    /// read it as that token. Text without them comes back as it was.
    static func defuse(_ text: String, specials: [String]) -> String {
        var text = text
        for special in specials where text.contains(special) {
            text = text.replacingOccurrences(of: special, with: String(special.prefix(1)) + "\u{200B}" + special.dropFirst())
        }
        return text
    }

    /// The model's control tokens (`<|im_start|>`, `<|eot_id|>` …) and user-defined ones that look like tags
    /// (`<think>`), longest first. Other user-defined tokens (runs of spaces in some vocabularies) are ordinary text.
    private static func specialTexts(_ vocab: OpaquePointer?) -> [String] {
        guard let vocab else { return [] }
        let control = LLAMA_TOKEN_ATTR_CONTROL.rawValue, userDefined = LLAMA_TOKEN_ATTR_USER_DEFINED.rawValue
        var texts = Set<String>()
        for token in 0..<llama_vocab_n_tokens(vocab) {
            let attributes = llama_vocab_get_attr(vocab, token).rawValue
            guard attributes & (control | userDefined) != 0, let raw = llama_vocab_get_text(vocab, token) else { continue }
            let text = String(cString: raw)
            guard text.count > 1, attributes & control != 0 || text.hasPrefix("<") && text.hasSuffix(">") else { continue }
            texts.insert(text)
        }
        return texts.sorted { $0.count > $1.count }
    }

    private static func apply(_ template: String, _ messages: [ChatMessage]) -> String? {
        // The C strings must live through the call.
        let roles = messages.map { strdup($0.role.rawValue) }
        let contents = messages.map { strdup($0.content) }
        defer { (roles + contents).forEach { free($0) } }
        let chat = zip(roles, contents).map { llama_chat_message(role: $0, content: $1) }
        var buffer = [CChar](repeating: 0, count: max(1024, 2 * messages.reduce(0) { $0 + $1.content.utf8.count }))
        var length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        if length > Int32(buffer.count) {
            buffer = [CChar](repeating: 0, count: Int(length) + 1)
            length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        }
        guard length > 0 else { return nil }   // a template llama.cpp doesn't know
        return String(decoding: buffer[0..<Int(length)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func tokenize(_ text: String, special: Bool) -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        var tokens = [llama_token](repeating: 0, count: utf8.count + 8)
        var count = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &tokens, Int32(tokens.count), special, special)
        if count < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-count))
            count = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &tokens, Int32(tokens.count), special, special)
        }
        return Array(tokens.prefix(Int(max(count, 0))))
    }

    /// The bytes of one token's text (special tokens left out).
    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if length < 0 {
            buffer = [CChar](repeating: 0, count: Int(-length))
            length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(Int(max(length, 0))).map { UInt8(bitPattern: $0) }
    }

    /// Splits `bytes` into the text of its whole characters and an unfinished character at the end (a token can end
    /// halfway through a Bengali letter or an emoji). Bytes that can never become a character pass on as U+FFFD.
    static func completeCharacters(_ bytes: [UInt8]) -> (text: String, rest: [UInt8]) {
        guard !bytes.isEmpty else { return ("", []) }
        var cut = bytes.count
        // A lead byte in the last three whose sequence isn't complete yet.
        for back in 1...min(3, bytes.count) {
            let byte = bytes[bytes.count - back]
            guard byte & 0xC0 == 0x80 else {
                let needed = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
                if needed > back { cut = bytes.count - back }
                break
            }
        }
        return (String(decoding: bytes[0..<cut], as: UTF8.self), Array(bytes[cut...]))
    }
}

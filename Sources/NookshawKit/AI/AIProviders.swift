#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

/// What the user sees before content leaves the Mac: the provider, and the files or items going with the request (or,
/// for a batch, how many). Nothing is sent until they confirm.
public struct AIDisclosure: Sendable, Equatable {
    public let provider: String
    public let items: [String]
    /// A batch's item count (shown instead of listing every item); nil for a single request.
    public let batchCount: Int?

    public init(provider: String, items: [String], batchCount: Int? = nil) {
        self.provider = provider
        self.items = items
        self.batchCount = batchCount
    }

    public var title: String { "Send to \(provider)?" }

    public var message: String {
        let what: String
        if let batchCount {
            what = "\(batchCount) \(batchCount == 1 ? "item" : "items")"
        } else if items.isEmpty {
            what = "your question"
        } else {
            let shown = items.prefix(8).joined(separator: "\n")
            what = shown + (items.count > 8 ? "\n…and \(items.count - 8) more" : "")
        }
        return "This leaves your Mac. Text from these goes to \(provider):\n\n\(what)"
    }
}

public enum AIError: Error, Equatable, CustomStringConvertible {
    /// AI is turned off: nothing was created or sent.
    case off
    /// The user declined the disclosure: nothing was sent.
    case declined
    /// The local model isn't on this Mac yet (Settings → AI → Download).
    case noModel

    public var description: String {
        switch self {
        case .off: "AI is turned off (Settings → AI)"
        case .declined: "Nothing was sent"
        case .noModel: "The local AI model isn't downloaded yet (Settings → AI)"
        }
    }
}

/// The one way the AI actions get a model, behind the AI switch. With AI off it creates nothing: no helper, no Keychain
/// read, no `URLSession`. With AI on it creates the chosen provider on first use only (the local helper still starts
/// only on its first request). Cloud providers read the key from `keys` as a request is built, and `prepare` asks for
/// the disclosure before handing one out. Turning AI off (or changing provider) stops what was created: a running local
/// request is cancelled and the helper exits.
public final class AIProviders: @unchecked Sendable {
    private let lock = NSLock()
    private var config: AIConfig
    private let keys: any APIKeyStore
    private let makeLocal: @Sendable () -> (any LLMProvider)?
    private let makeSession: @Sendable () -> URLSession
    private var current: (any LLMProvider)?
    private var currentKind: AIProviderKind?

    /// `makeLocal`: the local model (a `LocalLLM` over `nook generate-worker`), or nil when its file isn't there.
    /// `makeSession`: the cloud providers' session, made only when one is created.
    public init(config: AIConfig, keys: any APIKeyStore, makeLocal: @escaping @Sendable () -> (any LLMProvider)?,
                makeSession: @escaping @Sendable () -> URLSession = { URLSession(configuration: .ephemeral) }) {
        self.config = config
        self.keys = keys
        self.makeLocal = makeLocal
        self.makeSession = makeSession
    }

    public var settings: AIConfig { lock.withLock { config } }

    /// The provider that was created, if any (for tests and the menu: nothing is created by asking this).
    public var existing: (any LLMProvider)? { lock.withLock { current } }

    /// New settings. AI off, or another provider, stops the one that was running. A new idle time goes to the local
    /// model as it is: it applies from its next idle spell, and a running answer isn't cut off for it.
    public func update(_ new: AIConfig) {
        let stale = lock.withLock { () -> (any LLMProvider)? in
            let old = config
            config = new
            guard !new.enabled || new.provider != old.provider || new.cloudModel != old.cloudModel
                    || new.openAIBaseURL != old.openAIBaseURL
                    || new.openAIContextTokens != old.openAIContextTokens else {
                (current as? LocalLLM)?.idleSeconds = new.idleSeconds
                return nil
            }
            defer {
                current = nil
                currentKind = nil
            }
            return current
        }
        if let stale { Self.stop(stale) }
    }

    /// Ends everything now (AI turned off, app quitting).
    public func stop() {
        let running = lock.withLock { () -> (any LLMProvider)? in
            defer {
                current = nil
                currentKind = nil
            }
            return current
        }
        if let running { Self.stop(running) }
    }

    /// Doesn't wait: the settings that call this run on the main thread, and a local helper takes up to 3 s to quit.
    private static func stop(_ provider: any LLMProvider) {
        if let local = provider as? LocalLLM {
            DispatchQueue.global(qos: .utility).async { local.stop() }
        } else {
            provider.cancel()
        }
    }

    /// The chosen provider, created on first use. Throws `.off` with AI off (creating nothing).
    public func provider() throws -> any LLMProvider {
        try providerAndKind().provider
    }

    /// The provider with its kind, read under one lock, so the disclosure is decided by what was actually handed out.
    private func providerAndKind() throws -> (provider: any LLMProvider, kind: AIProviderKind) {
        try lock.withLock {
            guard config.enabled else { throw AIError.off }
            if let current, let currentKind, currentKind == config.provider { return (current, currentKind) }
            let made: any LLMProvider
            switch config.provider {
            case .local:
                guard let local = makeLocal() else { throw AIError.noModel }
                (local as? LocalLLM)?.idleSeconds = config.idleSeconds
                made = local
            case .openAI, .anthropic:
                made = try makeCloud(config)
            }
            current = made
            currentKind = config.provider
            return (made, config.provider)
        }
    }

    /// The provider for a request the user started, after the disclosure when it's a cloud one: `confirm` gets what
    /// will be sent and says whether to go on. Declined: throws `.declined`, and nothing was sent.
    public func prepare(items: [String], batchCount: Int? = nil,
                        confirm: @Sendable (AIDisclosure) async -> Bool) async throws -> any LLMProvider {
        let (provider, kind) = try providerAndKind()
        guard kind.isCloud else { return provider }
        guard await confirm(AIDisclosure(provider: provider.label, items: items, batchCount: batchCount)) else {
            throw AIError.declined
        }
        return provider
    }

    private func makeCloud(_ config: AIConfig) throws -> any LLMProvider {
        #if canImport(FoundationNetworking)
        throw LLMError.unavailable("cloud providers need macOS")
        #else
        let keys = keys, kind = config.provider
        let key: @Sendable () throws -> String? = { try keys.key(for: kind) }
        switch kind {
        case .openAI:
            guard let base = URL(string: config.openAIBaseURL), base.scheme == "https" || base.scheme == "http",
                  !config.openAIModel.isEmpty else {
                throw LLMError.unavailable("set the endpoint's address and model in Settings → AI")
            }
            // Plain http would send the key and the file text in the clear: only to a server on this Mac.
            guard base.scheme == "https" || Self.isLoopback(base.host) else {
                throw LLMError.unavailable("the endpoint must use https (http only for localhost)")
            }
            return OpenAICompatibleLLM(baseURL: base, model: config.openAIModel,
                                       contextTokens: max(1024, config.openAIContextTokens), session: makeSession(),
                                       key: key)
        default:
            guard !config.anthropicModel.isEmpty else {
                throw LLMError.unavailable("set the Anthropic model in Settings → AI")
            }
            return AnthropicLLM(model: config.anthropicModel, session: makeSession(), key: key)
        }
        #endif
    }

    /// localhost, 127.x.x.x or ::1: a server on this Mac (Ollama, LM Studio).
    static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }
}

import Foundation

/// Which model answers: the local one (the default), or a cloud provider with the user's own key.
public enum AIProviderKind: String, Sendable, CaseIterable, Codable {
    case local
    case openAI = "openai"
    case anthropic

    public var isCloud: Bool { self != .local }

    /// What Settings and the disclosure call it.
    public var title: String {
        switch self {
        case .local: "This Mac"
        case .openAI: "OpenAI-compatible"
        case .anthropic: "Anthropic"
        }
    }
}

/// The AI settings, as plain values. Off by default, and local by default: a cloud provider is used only once the
/// user picks it. The API key is never part of this (it lives in the Keychain, `APIKeyStore`), so saving these can't
/// write it anywhere.
///
/// Keys in the defaults domain: aiEnabled, aiProvider, aiIdleSeconds, aiOpenAIBaseURL, aiOpenAIModel, aiOpenAIContext,
/// aiAnthropicModel.
public struct AIConfig: Sendable, Equatable {
    public var enabled = false
    public var provider = AIProviderKind.local
    /// The local helper exits this long after its last request (`LocalLLMConfig.idleSeconds`).
    public var idleSeconds: Double = 120
    /// An OpenAI-compatible endpoint's base, the part before "/chat/completions".
    public var openAIBaseURL = "https://api.openai.com/v1"
    public var openAIModel = ""
    /// The endpoint's context in tokens: a local server (Ollama, LM Studio) often has far less than OpenAI's models.
    public var openAIContextTokens = 32_000
    public var anthropicModel = "claude-sonnet-5-5"

    public init() {}

    /// AI is on and a cloud provider is picked: content may leave the Mac (after the disclosure).
    public var usesCloud: Bool { enabled && provider.isCloud }

    /// The model the chosen cloud provider runs ("" for local).
    public var cloudModel: String {
        switch provider {
        case .local: ""
        case .openAI: openAIModel
        case .anthropic: anthropicModel
        }
    }

    public static func load(_ defaults: UserDefaults) -> AIConfig {
        var config = AIConfig()
        config.enabled = defaults.bool(forKey: "aiEnabled")
        config.provider = defaults.string(forKey: "aiProvider").flatMap(AIProviderKind.init) ?? .local
        if defaults.object(forKey: "aiIdleSeconds") != nil {
            config.idleSeconds = max(1, defaults.double(forKey: "aiIdleSeconds"))
        }
        config.openAIBaseURL = defaults.string(forKey: "aiOpenAIBaseURL") ?? config.openAIBaseURL
        config.openAIModel = defaults.string(forKey: "aiOpenAIModel") ?? config.openAIModel
        if defaults.object(forKey: "aiOpenAIContext") != nil {
            config.openAIContextTokens = max(1024, defaults.integer(forKey: "aiOpenAIContext"))
        }
        config.anthropicModel = defaults.string(forKey: "aiAnthropicModel") ?? config.anthropicModel
        return config
    }

    public func save(_ defaults: UserDefaults) {
        defaults.set(enabled, forKey: "aiEnabled")
        defaults.set(provider.rawValue, forKey: "aiProvider")
        defaults.set(idleSeconds, forKey: "aiIdleSeconds")
        defaults.set(openAIBaseURL, forKey: "aiOpenAIBaseURL")
        defaults.set(openAIModel, forKey: "aiOpenAIModel")
        defaults.set(openAIContextTokens, forKey: "aiOpenAIContext")
        defaults.set(anthropicModel, forKey: "aiAnthropicModel")
    }
}

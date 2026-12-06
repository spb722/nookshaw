#if canImport(Security)
import Foundation
import Testing
@testable import NookshawKit

/// The API key lives in the Keychain only. These use a service of their own (never the app's
/// `com.spb722.Nookshaw.ai`) and delete it afterwards.
@Suite(.serialized) struct APIKeyStoreTests {
    static let key = "sk-ant-test-\(UUID().uuidString)"
    let store = KeychainKeyStore(service: "com.spb722.Nookshaw.ai.tests.\(UUID().uuidString)")

    @Test func theKeyRoundTripsThroughTheKeychain() throws {
        defer { AIProviderKind.allCases.forEach { try? store.delete(for: $0) } }
        #expect(store.service != KeychainKeyStore.defaultService)
        #expect(try store.key(for: .anthropic) == nil)
        #expect(try !store.hasKey(for: .anthropic))
        try store.save(Self.key, for: .anthropic)
        #expect(try store.key(for: .anthropic) == Self.key)
        #expect(try store.hasKey(for: .anthropic) && !store.hasKey(for: .openAI))
        #expect(try store.key(for: .openAI) == nil)   // one item per provider
        try store.save("  sk-other\n", for: .anthropic)
        #expect(try store.key(for: .anthropic) == "sk-other")   // replaced, trimmed
        try store.save("", for: .anthropic)                     // empty deletes
        #expect(try store.key(for: .anthropic) == nil)
        #expect(try !store.hasKey(for: .anthropic))
        try store.delete(for: .anthropic)                       // nothing there: fine
    }

    /// Saving the AI settings and the key writes the key to the Keychain only: not to the defaults (the settings
    /// file), and not into anything a log line or error would print.
    @Test func theKeyIsNeverInTheSettings() throws {
        defer { AIProviderKind.allCases.forEach { try? store.delete(for: $0) } }
        let suite = "NookshawAIKey-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var config = AIConfig()
        config.enabled = true
        config.provider = .anthropic
        config.save(defaults)
        try store.save(Self.key, for: .anthropic)
        let saved = defaults.persistentDomain(forName: suite) ?? [:]
        #expect(!saved.isEmpty)
        #expect(!"\(saved)".contains(Self.key))
        #expect(!"\(config)".contains(Self.key))
        #expect(!"\(store)".contains(Self.key))
        #expect(!"\(APIKeyError.keychain(-25300))".contains(Self.key))
    }
}
#endif

#if !os(Windows) && !canImport(FoundationNetworking)
import Foundation
import Testing
@testable import NookshawKit

/// The AI switch (`AIProviders`): off by default, and while it's off searching and indexing go on as ever with no
/// provider, helper, session or key read; on, a provider is made only when an action asks for one, and turning AI off
/// stops it.
@Suite struct AIGateTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawAIGate-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    final class Made: @unchecked Sendable {
        let local = Counter(), sessions = Counter()
        let fake = FakeLLM(replies: ["ok"], label: "Local · fake")
    }

    func providers(_ config: AIConfig, _ made: Made, keys: CountingKeyStore) -> AIProviders {
        AIProviders(config: config, keys: keys, makeLocal: {
            made.local.add()
            return made.fake
        }, makeSession: {
            made.sessions.add()
            return URLSession(configuration: .ephemeral)
        })
    }

    @Test func aiIsOffAndLocalByDefault() throws {
        let config = AIConfig()
        #expect(!config.enabled && config.provider == .local && !config.usesCloud)
        #expect(config.idleSeconds == 120)
        let suite = "NookshawAIGate-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AIConfig.load(defaults) == config)   // a fresh profile
        var changed = config
        changed.enabled = true
        changed.provider = .anthropic
        changed.idleSeconds = 30
        changed.openAIContextTokens = 8192
        changed.save(defaults)
        #expect(AIConfig.load(defaults) == changed)
    }

    @Test func withAIOffSearchingAndIndexingCreateNoProviderOrHelper() async throws {
        let made = Made()
        let keys = CountingKeyStore([.openAI: "sk-x", .anthropic: "sk-y"])
        let ai = providers(AIConfig(), made, keys: keys)

        // Index a folder and search it, as the app does all day with AI off.
        let files = URL(fileURLWithPath: FolderSelection.realPath(folder.path)).appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("The lease ends on 31 March 2027.".utf8).write(to: files.appendingPathComponent("lease.txt"))
        try Data("Invoice from Stripe, due 17 September.".utf8).write(to: files.appendingPathComponent("invoice.txt"))
        let store = try IndexStore(directory: folder.appendingPathComponent("index"))
        let embedder = FakeEmbedder()
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })
        #expect(try indexer.sync([files]).added == 2)
        try indexer.run()
        let hits = try Searcher(store: store).search("lease", queryVector: FakeEmbedder.vector(for: "lease"))
        #expect(hits.contains { $0.path.hasSuffix("lease.txt") })

        // And the AI actions, had something asked: refused, with nothing made.
        #expect(throws: AIError.off) { _ = try ai.provider() }
        await #expect(throws: AIError.off) { _ = try await ai.prepare(items: ["lease.txt"]) { _ in true } }
        #expect(ai.existing == nil)
        #expect(made.local.value == 0)      // no LocalLLM, so no helper process
        #expect(made.sessions.value == 0)   // no URLSession
        #expect(keys.reads == 0)            // no Keychain read
        #expect(made.fake.requests.isEmpty)
    }

    @Test func turnedOnTheProviderIsMadeOnlyWhenAsked() throws {
        let made = Made()
        var config = AIConfig()
        config.enabled = true
        let ai = providers(config, made, keys: CountingKeyStore())
        #expect(made.local.value == 0 && ai.existing == nil)   // turning it on makes nothing yet
        let first = try ai.provider()
        #expect(first.label == "Local · fake")
        #expect(try ai.provider() === first)
        #expect(made.local.value == 1 && made.sessions.value == 0)
    }

    @Test func turningAIOffStopsAndDropsTheProvider() throws {
        let made = Made()
        var config = AIConfig()
        config.enabled = true
        let ai = providers(config, made, keys: CountingKeyStore())
        _ = try ai.provider()
        config.enabled = false
        ai.update(config)
        #expect(ai.existing == nil)
        #expect(throws: AIError.off) { _ = try ai.provider() }
        #expect(made.local.value == 1)
    }

    @Test func noLocalModelSaysSo() {
        var config = AIConfig()
        config.enabled = true
        let ai = AIProviders(config: config, keys: CountingKeyStore(), makeLocal: { nil })
        #expect(throws: AIError.noModel) { _ = try ai.provider() }
    }

    @Test func aCloudProviderNeedsItsSettings() throws {
        var config = AIConfig()
        config.enabled = true
        config.provider = .openAI   // no model yet
        let made = Made()
        let ai = providers(config, made, keys: CountingKeyStore())
        #expect(throws: LLMError.self) { _ = try ai.provider() }
        config.openAIModel = "small"
        ai.update(config)
        #expect(try ai.provider().label == "Cloud · OpenAI-compatible · small")
        #expect(made.sessions.value == 1 && made.local.value == 0)
    }

    /// Plain http would send the key and the text in the clear: only a server on this Mac may use it.
    @Test func anHTTPEndpointMustBeOnThisMac() throws {
        var config = AIConfig()
        config.enabled = true
        config.provider = .openAI
        config.openAIModel = "small"
        let ai = providers(config, Made(), keys: CountingKeyStore())
        for remote in ["http://example.com/v1", "http://192.168.1.20:11434/v1", "http://127.0.0.1.evil.com/v1",
                       "ftp://localhost/v1"] {
            config.openAIBaseURL = remote
            ai.update(config)
            #expect(throws: LLMError.self, "\(remote)") { _ = try ai.provider() }
        }
        for local in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://[::1]:8080/v1",
                      "https://example.com/v1"] {
            config.openAIBaseURL = local
            ai.update(config)
            #expect(try ai.provider().label == "Cloud · OpenAI-compatible · small", "\(local)")
        }
        // A local server's smaller context is used for fitting requests.
        #expect(try ai.provider().contextTokens == 32_000)
        config.openAIContextTokens = 8192
        ai.update(config)
        #expect(try ai.provider().contextTokens == 8192)
    }

    /// A new idle time reaches the local model as it is (no restart, nothing running cut off), and a model made later
    /// gets the current one, not the one AI was turned on with.
    @Test func aNewIdleTimeKeepsTheLocalModel() throws {
        var config = AIConfig()
        config.enabled = true
        config.idleSeconds = 120
        let ai = AIProviders(config: config, keys: CountingKeyStore(), makeLocal: {
            LocalLLM(LocalLLMConfig(executable: URL(fileURLWithPath: "/nonexistent"), arguments: []), label: "Local")
        })
        let local = try #require(try ai.provider() as? LocalLLM)
        #expect(local.idleSeconds == 120)
        config.idleSeconds = 30
        ai.update(config)
        #expect(ai.existing === local)
        #expect(local.idleSeconds == 30)

        config.provider = .anthropic
        ai.update(config)
        config.provider = .local
        config.idleSeconds = 45
        ai.update(config)
        let again = try #require(try ai.provider() as? LocalLLM)
        #expect(again !== local)
        #expect(again.idleSeconds == 45)
    }
}
#endif

import NookshawKit
import Foundation

/// The AI feature's settings (`AIConfig`: off and local by default), read and saved through `AppSettings.defaults`, so
/// launch arguments override them (`-aiEnabled YES`) and `-defaultsSuite` keeps test runs apart. The API key is not
/// here: it's in the Keychain, under `-aiKeychainService` in dev runs (never the real item there).
nonisolated struct AISettings: Sendable {
    var config: AIConfig
    /// Where the local model is downloaded to: the models folder (`-modelsDir`), next to the search model.
    var modelsDirectory: URL
    var keychainService: String
    /// Where `ai.sqlite` (categories, tags, batches, the rename journal) lives: `-aiDirectory`, else the index's folder
    /// when `-indexDir` moves it (so a dev run never opens the real one), else Application Support.
    var aiDirectory: URL

    static func load() -> AISettings {
        let defaults = AppSettings.defaults
        return AISettings(
            config: AIConfig.load(defaults),
            modelsDirectory: defaults.string(forKey: "modelsDir").map(AppSettings.folderURL) ?? ModelFiles.installed,
            keychainService: defaults.string(forKey: "aiKeychainService") ?? KeychainKeyStore.defaultService,
            aiDirectory: defaults.string(forKey: "aiDirectory").map(AppSettings.folderURL)
                ?? defaults.string(forKey: "indexDir").map(AppSettings.folderURL) ?? AppPaths.applicationSupport)
    }

    static func save(_ config: AIConfig) {
        config.save(AppSettings.defaults)
    }
}

import AppKit
import NookshawKit
import Observation

/// The AI feature in the app: the switch, the provider settings, the local model's download, the API key, the menu
/// section, and the two prompts every AI action goes through (the power warning for the local model, the disclosure
/// for a cloud one).
///
/// The user's rule: a model runs only for something the user asked for, or in a one-time batch the user started;
/// nothing in the background. So with AI off this holds no provider: no helper, no Keychain read, no network session,
/// and the menu has no AI items. With AI on, the provider is made on the first action (`AIProviders`) and the local
/// helper starts on its first request and exits when idle. Creating this starts nothing, and nothing here downloads
/// the model on its own: only the Download button does.
@Observable
final class AIController {
    private(set) var config: AIConfig
    /// Whether a key is saved: set when one is saved or removed, and looked up (attributes only, `hasKey`) when
    /// Settings shows the cloud section with AI on. The key itself is never read back for display: it's read only as
    /// a cloud request goes out.
    private(set) var keySaved: [AIProviderKind: Bool] = [:]
    private(set) var keyProblem: String?
    /// Why the last action got no model (AI off, too hot, declined…), for its window to say.
    @ObservationIgnored private(set) var lastProblem: String?
    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored private let power: PowerPolicy
    @ObservationIgnored private let settings: AISettings
    @ObservationIgnored private(set) var providers: AIProviders?
    @ObservationIgnored private var madeDownload: ModelDownload?
    /// `ai.sqlite`, opened the first time an action needs it (never while AI is off).
    @ObservationIgnored let store: AIStoreHandle
    /// Debug runs only (`-debugAIReply`): answers come from this fake instead of a real model.
    @ObservationIgnored var debugProvider: (any LLMProvider)?
    /// Every AI action goes through here (`AIActions`); the windows and the menus are its callers.
    @ObservationIgnored private(set) lazy var actions = AIActions(app: app, ai: self)
    @ObservationIgnored private var madeCategorizer: AICategorizer?
    var categorizer: AICategorizer {
        if let madeCategorizer { return madeCategorizer }
        let made = AICategorizer(app: app, ai: self)
        madeCategorizer = made
        return made
    }
    @ObservationIgnored private(set) lazy var askWindow = AskWindowController(app: app, ai: self)
    @ObservationIgnored private(set) lazy var fileWindow = AIFileWindowController(app: app, ai: self)
    @ObservationIgnored private(set) lazy var renameWindow = RenameWindowController(app: app, ai: self)

    init(app: AppController, power: PowerPolicy, settings: AISettings = .load()) {
        self.app = app
        self.power = power
        self.settings = settings
        config = settings.config
        store = AIStoreHandle(directory: settings.aiDirectory)
        if config.enabled { makeProviders() }
        updateTagFilter()
        log("ai: \(config.enabled ? "on (\(config.provider.rawValue))" : "off")")
        ResultMenu.extraActions.append { [weak self] url in self?.resultItems(url) ?? [] }
        app.featureWindowsOpen.append { [weak self] in self?.anyWindowOpen == true }
    }

    /// Settings' category counts, the last ones worked out (`Engine.categoryCounts`): shown at once when Settings
    /// opens again, while fresh ones are counted.
    var categoryCounts: [String: Int] = [:]

    var isOn: Bool { config.enabled }

    /// The local model's download (`ModelFiles.ai`), made when Settings first shows it: looking at the disk only.
    var download: ModelDownload {
        if let madeDownload { return madeDownload }
        let made = ModelDownload(folder: settings.modelsDirectory, model: ModelFiles.ai)
        madeDownload = made
        return made
    }

    var keys: any APIKeyStore { KeychainKeyStore(service: settings.keychainService) }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != config.enabled else { return }
        update { $0.enabled = on }
        log("ai: \(on ? "on" : "off")")
    }

    func setProvider(_ kind: AIProviderKind) {
        guard kind != config.provider else { return }
        update { $0.provider = kind }
        log("ai: provider \(kind.rawValue)")
    }

    func setCloud(openAIBaseURL: String? = nil, openAIModel: String? = nil, openAIContextTokens: Int? = nil,
                  anthropicModel: String? = nil) {
        update { config in
            if let openAIContextTokens { config.openAIContextTokens = max(1024, openAIContextTokens) }
            if let openAIBaseURL { config.openAIBaseURL = openAIBaseURL.trimmingCharacters(in: .whitespaces) }
            if let openAIModel { config.openAIModel = openAIModel.trimmingCharacters(in: .whitespaces) }
            if let anthropicModel { config.anthropicModel = anthropicModel.trimmingCharacters(in: .whitespaces) }
        }
    }

    private func update(_ change: (inout AIConfig) -> Void) {
        var new = config
        change(&new)
        guard new != config else { return }
        config = new
        AISettings.save(new)
        if new.enabled {
            if let providers { providers.update(new) } else { makeProviders() }
        } else {
            // Off: a running batch pauses (to resume later), a running request is cancelled and the helper exits;
            // nothing AI is kept.
            madeCategorizer?.stop()
            providers?.stop()
            providers = nil
        }
        updateTagFilter()
    }

    /// Search's `tag:` filter works only while AI is on; off, a `tag:` token is an ordinary word again.
    private func updateTagFilter() {
        TagFilter.lookup = config.enabled ? store.tagLookup : nil
    }

    private func makeProviders() {
        let folder = settings.modelsDirectory
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/nook")
        let devHelper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nook")
        let log = app.model.settings.indexDirectory.appendingPathComponent("generate-worker.log")
        // The idle time isn't captured here: `AIProviders` gives the model the current one.
        providers = AIProviders(config: config, keys: keys, makeLocal: {
            let model = folder.appendingPathComponent(ModelFiles.aiFile.name)
            guard !ModelFiles.ai.isPlaceholder, FileManager.default.fileExists(atPath: model.path) else { return nil }
            let executable = FileManager.default.isExecutableFile(atPath: helper.path) ? helper : devHelper ?? helper
            var local = LocalLLMConfig.helper(executable, model: model)
            local.log = log
            return LocalLLM(local, label: "Local · \(ModelFiles.ai.name)")
        })
    }

    /// Settings → Remove: the helper goes first (it holds the model's few GB until its idle exit otherwise), and the
    /// next request says the model isn't downloaded rather than failing to load it.
    func removeModel() {
        providers?.stop()
        download.remove()
        log("ai: local model removed")
    }

    /// Saves the key for `provider` in the Keychain ("" removes it). Never logged, never in the defaults.
    func saveKey(_ key: String, for provider: AIProviderKind) {
        do {
            try keys.save(key, for: provider)
            keySaved[provider] = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            keyProblem = nil
            log("ai: \(provider.rawValue) key \(keySaved[provider] == true ? "saved in" : "removed from") the Keychain")
        } catch {
            keyProblem = "Couldn't save the key (\(error))"
            log("ai: \(provider.rawValue) key: \(error)")
        }
    }

    /// Settings shows the key's state: looked up without reading the key, and only with AI on (off, no Keychain access).
    func lookUpKey(for provider: AIProviderKind) {
        guard isOn, provider.isCloud, keySaved[provider] == nil else { return }
        keySaved[provider] = (try? keys.hasKey(for: provider)) ?? false
    }

    /// What answers are labelled with: "Local · <model>" or "Cloud · Anthropic · <model>".
    var providerLabel: String {
        if let debugProvider { return debugProvider.label }
        return config.provider.isCloud
            ? "Cloud · \(config.provider.title) · \(config.cloudModel.isEmpty ? "no model set" : config.cloudModel)"
            : "Local · \(ModelFiles.ai.name)"
    }

    // MARK: Before a request

    /// The power rules for a local request (`PowerPolicy.aiBlocker`): fine, or warned and continued, true; refused or
    /// not continued, false. A cloud provider skips them (it doesn't heat the Mac). `canPrompt` false (`nook ask`):
    /// nobody is at the app to answer an alert, so a warning refuses too and the caller says why (`lastProblem`).
    func mayRunLocally(interactive: Bool = true, canPrompt: Bool = true) -> Bool {
        guard !config.provider.isCloud, let block = power.aiBlocker(interactive: interactive) else { return true }
        log("ai: power says \(block)")
        guard interactive, canPrompt, !AppController.offscreen else { return false }   // a batch pauses instead
        let confirmation = Self.powerConfirmation(block, cloudAvailable: offersCloud(block))
        guard case .warn = block else {
            Confirm.run(confirmation)
            return false
        }
        return Confirm.run(confirmation).confirmed
    }

    /// A cloud provider has a key saved, so the very-hot refusal can offer it (Settings → AI). Asked only then: the
    /// Keychain is checked for the key's presence, never read.
    private func offersCloud(_ block: AIPowerBlock) -> Bool {
        guard case .refuse = block else { return false }
        return AIProviderKind.allCases.filter(\.isCloud).contains { kind in
            keySaved[kind] ?? (try? keys.hasKey(for: kind)) ?? false
        }
    }

    /// A warning asks, with Continue the default as it was; a refusal only says why, with OK.
    static func powerConfirmation(_ block: AIPowerBlock, cloudAvailable: Bool) -> ConfirmationSpec {
        let title = switch block.reason {
        case AIPowerRules.warm: "Your Mac is warm"
        case AIPowerRules.tooHot: "Your Mac is very hot"
        case AIPowerRules.lowPower: "Low Power Mode is on"
        case let why: why
        }
        guard case .warn(let why) = block else {
            return ConfirmationSpec(kind: .warning, title: title,
                                    body: AIPowerRules.message(block, cloudAvailable: cloudAvailable),
                                    primary: "OK", secondary: nil, icon: .thermometer)
        }
        // The title already says why, so the body leaves out the rules' "Mac is warm: " lead.
        let cost = why == AIPowerRules.warm ? "makes it work harder and may spin up the fans"
            : "makes the Mac work harder"
        return ConfirmationSpec(kind: .warning, title: title,
                                body: "Running the local model now \(cost). Continue anyway?",
                                primary: "Continue", secondary: "Not Now",
                                icon: why == AIPowerRules.lowPower ? nil : .thermometer)
    }

    /// The disclosure before content goes to a cloud provider: true only when the user confirms. Offscreen debug runs
    /// never confirm.
    func confirm(_ disclosure: AIDisclosure) async -> Bool {
        let confirmation = Self.disclosureConfirmation(disclosure)
        log("ai: disclosure for \(disclosure.batchCount.map { "\($0) items" } ?? "\(disclosure.items.count) files")")
        guard !AppController.offscreen else { return false }
        let confirmed = Confirm.run(confirmation).confirmed
        log("ai: disclosure \(confirmed ? "confirmed" : "declined")")
        return confirmed
    }

    /// "Send to Anthropic?" with the files as chips; a batch or a bare question says what goes instead. Send is the
    /// default, as it was.
    static func disclosureConfirmation(_ disclosure: AIDisclosure) -> ConfirmationSpec {
        let ran = WhereItRan(providerLabel: disclosure.provider)
        let name = if case .cloud(let name) = ran.place { name } else { disclosure.provider }
        // "Anthropic (claude-sonnet-5-5)", as Categorize's confirmation names the reader.
        let reader = ran.model.flatMap { $0.isEmpty ? nil : "\(name) (\($0))" } ?? name
        let what = if let count = disclosure.batchCount {
            "Text from \(count) \(count == 1 ? "item" : "items") goes to \(reader)."
        } else if disclosure.items.isEmpty {
            "Your question goes to \(reader)."
        } else {
            "Text from \(disclosure.items.count == 1 ? "this file" : "these files") goes to \(reader):"
        }
        return ConfirmationSpec(kind: .cloud, title: "Send to \(name)?", body: "This leaves your Mac. " + what,
                                files: disclosure.batchCount == nil ? disclosure.items : [], primary: "Send")
    }

    /// The provider for an action the user started, after the power rules (local) or the disclosure (cloud). Nil
    /// when AI is off, the model is missing, the Mac is too hot or the user declined: then nothing was sent.
    /// `canPrompt` false shows no alert: a power warning or a disclosure counts as declined.
    func provider(for items: [String], batchCount: Int? = nil, canPrompt: Bool = true) async -> (any LLMProvider)? {
        lastProblem = nil
        guard let providers else {
            lastProblem = AIError.off.description
            return nil
        }
        // A batch isn't refused here: it starts, and waits while the power rules say so (`CategorizeBatch`).
        guard batchCount != nil || mayRunLocally(interactive: true, canPrompt: canPrompt) else {
            lastProblem = power.aiBlocker(interactive: true).map {
                // From the terminal a warning's question can't be answered: say where it can be.
                if case .warn(let why) = $0, !canPrompt {
                    return "\(why): Nookshaw asks before running the local model now, and can't ask from here. Ask in "
                        + "Nookshaw's Ask window, or try again later."
                }
                return AIPowerRules.message($0, cloudAvailable: offersCloud($0))
            } ?? "The local model can't run now"
            return nil
        }
        if let debugProvider { return debugProvider }
        do {
            return try await providers.prepare(items: items, batchCount: batchCount) { [weak self] disclosure in
                guard canPrompt else { return false }
                return await self?.confirm(disclosure) ?? false
            }
        } catch {
            log("ai: \(error)")
            lastProblem = "\(error)"
            return nil
        }
    }

    /// Whether a local batch must wait now, and why (`PowerPolicy.aiBlocker`); never for a cloud provider.
    var batchPowerBlock: String? {
        guard !config.provider.isCloud, debugProvider == nil else { return nil }
        return power.aiBlocker(interactive: false)?.reason
    }

    /// Why a local request already running must stop now: the Mac got very hot (`.refuse`). A warning doesn't stop
    /// it, since the user already chose to go on. Never for a cloud provider.
    var localRefusal: String? {
        guard !config.provider.isCloud, debugProvider == nil, let block = power.aiBlocker(interactive: true),
              case .refuse = block else { return nil }
        return AIPowerRules.message(block, cloudAvailable: offersCloud(block))
    }

    var anyWindowOpen: Bool {
        [askWindow.isVisible, fileWindow.isVisible, renameWindow.isVisible, madeCategorizer?.isVisible == true]
            .contains(true)
    }
}

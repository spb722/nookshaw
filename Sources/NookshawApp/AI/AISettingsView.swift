import AppKit
import NookshawKit
import SwiftUI

/// Settings → AI: the switch (off by default), which model answers, the local model's size and Download (never
/// started on its own), and the optional cloud provider with its key (saved to the Keychain only).
struct AISettingsView: View {
    @Bindable var state: SettingsState

    var body: some View {
        let ai = state.app.ai!
        SettingsCards {
            GroupCard {
                SettingToggle("Use AI for actions you start",
                              description: "Ask your files, summarize, check, categorize and rename, only when you ask. "
                                  + "Nothing runs in the background, and the model unloads after "
                                  + "\(idle(ai.config.idleSeconds)) idle.",
                              isOn: Binding(get: { ai.config.enabled }, set: { ai.setEnabled($0) }))
                SettingRow("Answers come from") {
                    NookSelect("Answers come from", selection: Binding(get: { ai.config.provider },
                                                                       set: { ai.setProvider($0) })) { kind in
                        kind.isCloud ? "\(kind.title) (cloud)" : kind.title
                    }
                }
                .disabled(!ai.isOn)
                SettingRow("Answers are labelled") {
                    whereItRan(ai.providerLabel)
                        .help("Which model produced this answer")
                }
            }
            LocalModelSection(ai: ai, download: ai.download, state: state)
            if ai.config.provider.isCloud {
                CloudSection(ai: ai)
            }
            if ai.isOn {
                CategoriesSection(ai: ai)
            }
        }
    }

    /// The tag for the label the AI windows show ("Local · <model>", "Cloud · Anthropic · <model>"), so the two
    /// agree, a debug model included.
    private func whereItRan(_ label: String) -> WhereItRan {
        let parts = label.components(separatedBy: " · ")
        if parts.first == "Cloud", parts.count >= 2 {
            return WhereItRan(.cloud(parts[1]), model: parts.dropFirst(2).joined(separator: " · "))
        }
        return WhereItRan(.thisMac, model: parts.dropFirst(parts.first == "Local" ? 1 : 0).joined(separator: " · "))
    }

    private func idle(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) seconds" : "\(Int(seconds / 60)) minutes"
    }
}

extension ConfirmationSpec {
    /// Return cancels, as it did when Remove had no key equivalent; Escape too.
    static var removeLocalModel: ConfirmationSpec {
        ConfirmationSpec(kind: .destructive, title: "Remove the local model (\(bytes(ModelFiles.ai.totalBytes)))?",
                         body: "AI actions with the local model won't work until you download it again.",
                         primary: "Remove", defaultChoice: .secondary)
    }
}

private struct LocalModelSection: View {
    let ai: AIController
    let download: ModelDownload
    /// Its window: Remove's confirmation shows as that window's sheet.
    let state: SettingsState

    var body: some View {
        GroupCard("Local model",
                  footnote: ModelFiles.ai.isPlaceholder
                      ? "The local model is being chosen (by an evaluation of small open models); its download comes "
                          + "with that. Nothing is downloaded until you press Download."
                      : "Runs on this Mac; nothing leaves it. Downloaded only when you press Download, and checked "
                          + "before use.") {
            SettingRow(ModelFiles.ai.name) { SettingValue(bytes(ModelFiles.ai.totalBytes)) }
            SettingRow("Status") {
                HStack(spacing: 10) {
                    if download.isReady, !ModelFiles.ai.isPlaceholder {
                        NookTag("Downloaded", style: .accent2, icon: .check)
                    } else {
                        SettingValue(status)
                    }
                    if !ModelFiles.ai.isPlaceholder {
                        switch download.phase {
                        case .needed, .failed:
                            Button {
                                download.start()
                            } label: {
                                Label { Text("Download (\(bytes(ModelFiles.ai.totalBytes)))") } icon: {
                                    Image(nook: .download).nookIcon(size: 12)
                                }
                            }
                            .buttonStyle(.nook(.primary))
                        case .downloading, .retrying, .verifying:
                            Button("Cancel") { download.remove() }
                                .buttonStyle(.nook(.secondary, size: .small))
                        case .ready:
                            Button("Remove…", action: confirmRemove)
                                .buttonStyle(.nook(.secondary, size: .small))
                        }
                    }
                }
            }
        }
    }

    private func confirmRemove() {
        Confirm.ask(.removeLocalModel, in: state.window) { answer in
            if answer.confirmed { ai.removeModel() }
        }
    }

    private var status: String {
        if ModelFiles.ai.isPlaceholder { return "Not chosen yet" }
        return download.isReady ? "Downloaded" : download.progressText
    }
}

private struct CloudSection: View {
    let ai: AIController
    @State private var key = ""
    @State private var baseURL = ""
    @State private var openAIModel = ""
    @State private var openAIContext = 32_000
    @State private var contextText = ""
    @State private var anthropicModel = ""
    @Environment(\.locale) private var locale

    var body: some View {
        let kind = ai.config.provider
        GroupCard("Cloud provider (optional)",
                  footnote: ai.keyProblem == nil
                      ? "Your key is kept in the Keychain, never in settings or logs. Before anything is sent, Nookshaw "
                          + "shows which files go to \(kind.title) and sends nothing until you confirm."
                      : nil) {
            // Applied as typed, so a request made with Settings still open uses (and discloses) what's shown.
            if kind == .openAI {
                SettingRow("Address") {
                    NookTextField("Address", text: $baseURL, prompt: "https://api.openai.com/v1")
                        .onChange(of: baseURL) { ai.setCloud(openAIBaseURL: baseURL) }
                        .modifier(CloudField())
                }
                SettingRow("Model") {
                    NookTextField("Model", text: $openAIModel)
                        .onChange(of: openAIModel) { ai.setCloud(openAIModel: openAIModel) }
                        .modifier(CloudField())
                }
                SettingRow("Context (tokens)") {
                    // Committed on Return or leaving the field, as a number-formatted field would.
                    NookTextField("Context (tokens)", text: $contextText, onSubmit: commitContext,
                                  onFocusChange: { if !$0 { commitContext() } })
                        .onChange(of: openAIContext) { ai.setCloud(openAIContextTokens: openAIContext) }
                        .modifier(CloudField())
                        .help("The model's context size on that server, so a long file is sent in parts that fit")
                }
            } else {
                SettingRow("Model") {
                    NookTextField("Model", text: $anthropicModel)
                        .onChange(of: anthropicModel) { ai.setCloud(anthropicModel: anthropicModel) }
                        .modifier(CloudField())
                }
            }
            SettingRow("API key") {
                HStack(spacing: 8) {
                    NookTextField("API key", text: $key,
                                  prompt: ai.keySaved[kind] == true ? "Saved" : "Paste to save or replace", secure: true)
                        .modifier(CloudField())
                    Button("Save") {
                        ai.saveKey(key, for: kind)
                        key = ""
                    }
                    .buttonStyle(.nook(.secondary, size: .small))
                    .disabled(key.isEmpty)
                    if ai.keySaved[kind] == true {
                        Button("Remove") { ai.saveKey("", for: kind) }
                            .buttonStyle(.nook(.ghost, size: .small))
                            .help("Delete the saved \(kind.title) key from the Keychain")
                    }
                }
            }
            if let problem = ai.keyProblem {
                ProblemRow(text: problem)
            }
        }
        .onAppear {
            ai.lookUpKey(for: kind)
            baseURL = ai.config.openAIBaseURL
            openAIModel = ai.config.openAIModel
            openAIContext = ai.config.openAIContextTokens
            contextText = openAIContext.formatted(Self.contextFormat.locale(locale))
            anthropicModel = ai.config.anthropicModel
        }
        .onChange(of: kind) { ai.lookUpKey(for: kind) }
        .onChange(of: ai.isOn) { ai.lookUpKey(for: kind) }
        .onDisappear {
            ai.setCloud(openAIBaseURL: baseURL, openAIModel: openAIModel, anthropicModel: anthropicModel)
        }
    }

    /// The format the field used as `TextField(value:format:)`, kept so it reads and shows numbers exactly as before.
    static let contextFormat = IntegerFormatStyle<Int>.number.grouping(.never)

    /// What the format reads from the typed text, or nil when it isn't a number (as lenient as the old field: "1e4" and
    /// localized digits count, and "32,000" reads as 32 since grouping is off).
    static func parseContext(_ text: String, locale: Locale) -> Int? {
        try? contextFormat.locale(locale).parseStrategy.parse(text)
    }

    /// The typed context size, when it's a number; otherwise the field goes back to the one in use.
    private func commitContext() {
        if let tokens = Self.parseContext(contextText, locale: locale) { openAIContext = tokens }
        contextText = openAIContext.formatted(Self.contextFormat.locale(locale))
    }
}

/// The categories a categorize batch picks from: the defaults plus the user's own, each with how many items have it.
/// Renaming one renames its tags; removing one removes its tags.
private struct CategoriesSection: View {
    let ai: AIController
    @State private var names: [String] = []
    @State private var newName = ""
    @State private var editing: String?
    @State private var edited = ""
    @State private var problem: String?

    var body: some View {
        GroupCard("Categories",
                  footnote: problem == nil
                      ? "A batch you start gives each file one or more of these; then search with tag:invoice. Nothing "
                          + "is categorized on its own."
                      : nil) {
            ForEach(names, id: \.self) { name in
                CardRow(verticalPadding: 8) {
                    HStack(spacing: 8) {
                        if editing == name {
                            NookTextField("Name", text: $edited, onSubmit: { rename(name) })
                            Button("Save") { rename(name) }
                                .buttonStyle(.nook(.secondary, size: .small))
                        } else {
                            Text(name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            if let count = ai.categoryCounts[name], count > 0 {
                                // The count opens the category in the search window: its files, by folder.
                                Button { open(name) } label: { NookTag("\(count)") }
                                    .buttonStyle(.plain)
                                    .help("Show the \(count) \(name) files")
                                    .accessibilityLabel("Show \(count) \(name) files")
                                    .pointerStyleLink()
                            }
                            Spacer(minLength: 8)
                            Button("Rename") {
                                editing = name
                                edited = name
                            }
                            .buttonStyle(.nook(.ghost, size: .small))
                            RemoveButton("Remove \(name) and its tags") {
                                change { try $0.removeCategory(name) }
                            }
                        }
                    }
                }
            }
            CardRow(verticalPadding: 10) {
                HStack(spacing: 8) {
                    NookTextField("New category", text: $newName, prompt: "Tax, Travel, School…", onSubmit: add)
                    Button("Add", action: add)
                        .buttonStyle(.nook(.secondary, size: .small))
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            SettingRow("Categorize files", description: "Start a batch over files you choose.") {
                Button("Categorize Files…") { ai.categorizer.show() }
                    .buttonStyle(.nook(.secondary))
            }
            if let problem {
                ProblemRow(text: problem)
            }
        }
        .onAppear(perform: reload)
    }

    private func add() {
        let name = newName
        change { try $0.addCategory(name) }
        if problem == nil { newName = "" }
    }

    private func rename(_ old: String) {
        let new = edited
        change { try $0.renameCategory(old, to: new) }
        if problem == nil { editing = nil }
    }

    private func change(_ body: (AIStore) throws -> Void) {
        guard let store = ai.store.open() else {
            problem = "Can't open the AI store"
            return
        }
        do {
            try body(store)
            problem = nil
        } catch {
            problem = "\(error)"
        }
        reload()
    }

    private func open(_ name: String) {
        ai.showCategory(name)
    }

    /// The categories, and how many files each has that a search would list: tag rows for files deleted, moved away
    /// or outside the searched folders don't count (`Engine.categoryCounts`).
    private func reload() {
        guard let store = ai.store.open() else { return }
        names = (try? store.categories()) ?? []
        let tagged = Dictionary(ai.store.taggedPaths().map { ($0.name, $0.paths) }, uniquingKeysWith: { first, _ in first })
        let engine = ai.app.engine
        Task {
            let live = await engine.categoryCounts(tagged)
            ai.categoryCounts = live
            log("settings: category counts \(live.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        }
    }
}

private extension View {
    /// The pointing hand over a control that reads as a link (macOS 15 has `pointerStyle`; 14 gets it from hover).
    func pointerStyleLink() -> some View {
        onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

/// A cloud setting's text field, at one width.
private struct CloudField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: 220)
    }
}

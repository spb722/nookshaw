import AppKit
import NookshawKit
import Observation
import SwiftUI

/// A feature's pane goes after these: one `case` line of its own here, one line in `title` and `SettingsPane`'s
/// switch, an entry in `SettingsNav.panes` (its sidebar group, place and symbol), and its view (`<Feature>SettingsView(state:)`)
/// in the feature's own file. The raw value is what `-debugWindow settings:<tab>` takes.
enum SettingsTab: String, CaseIterable {
    case general, folders, code, storage
    case keyboardLock
    case shelf
    case meetings
    case clipboard
    case ai
    case duplicates

    var title: String {
        switch self {
        case .general: "General"
        case .folders: "Folders"
        case .code: "Code"
        case .storage: "Storage & Privacy"
        case .keyboardLock: "Keyboard Lock"
        case .shelf: "Drop Shelf"
        case .meetings: "Meetings"
        case .clipboard: "Clipboard"
        case .ai: "AI"
        case .duplicates: "Duplicates"
        }
    }

    /// The sidebar's SF Symbol, from `SettingsNav` so the two can't disagree.
    var symbol: String {
        SettingsNav.panes.first { $0.rawValue == rawValue }?.symbol ?? "gearshape"
    }
}

/// Settings: a sidebar of panes in three groups (`SettingsNav`) beside the selected pane, which scrolls. The window is
/// as tall as the pane, within what the sidebar needs and the screen has room for. Folders is also where the index
/// shows how far along it is, folder by folder.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let state: SettingsState
    /// Folders → Add Folders…, a sheet on this window.
    let addSheet: AddFoldersController
    /// Code → Add Folders… (code search's folders), a sheet on this window.
    let codeSheet: AddFoldersController
    private unowned let app: AppController
    private var window: NSWindow?

    init(app: AppController) {
        self.app = app
        state = SettingsState(app: app)
        addSheet = AddFoldersController(app: app)
        codeSheet = AddFoldersController(app: app, code: true)
        super.init()
        state.addFolders = { [weak self] in self?.addFolders() }
        state.addCodeFolders = { [weak self] in self?.addCodeFolders() }
        state.selectTab = { [weak self] tab in self?.state.tab = tab }
        for sheet in [addSheet, codeSheet] {
            sheet.onAdded = { [weak self] in
                guard let self else { return }
                Task { await self.state.refresh() }
            }
        }
    }

    /// Opens Add Folders on the Folders pane.
    func addFolders() {
        addSheet.begin(on: window)
    }

    /// Opens the code folders' sheet on the Code pane.
    func addCodeFolders() {
        codeSheet.begin(on: window)
    }

    var isVisible: Bool { window?.isVisible == true }

    /// Has a window, on screen or not (debug runs draw it offscreen).
    var isOpen: Bool { window != nil }

    func close() {
        window?.close()
    }

    /// Opens Settings on `tab`, or on the pane shown last (General the first time).
    func show(_ tab: SettingsTab? = nil) {
        let window = self.window ?? makeWindow()
        if let tab { state.tab = tab }
        Task { await state.refresh() }
        app.present(window)
    }

    var selectedTab: SettingsTab { state.tab }

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: SettingsRoot(state: state).nookWindow())
        controller.sizingOptions = .preferredContentSize
        controller.safeAreaRegions = []   // the content runs under the transparent titlebar and pads itself
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.applyNookTitledChrome()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = state.tab.title   // hidden, but the Window menu and VoiceOver use it
        state.titleChanged = { [weak window] title in window?.title = title }
        window.center()
        self.window = window
        state.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        addSheet.end()
        codeSheet.end()
        window?.contentViewController = nil
        window = nil
        state.window = nil
        state.titleChanged = { _ in }
        app.windowClosed()
    }

    func snapshot(to url: URL) throws {
        guard let window else { throw Snapshot.Failure.noWindow }
        // Draw the same sidebar and pane without the live window's screen-height clamp or scroll viewport.
        let content = HStack(alignment: .top, spacing: 0) {
            SettingsSidebar(selection: Binding(get: { self.state.tab }, set: { self.state.tab = $0 }))
                .frame(width: SettingsRoot.sidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Theme.surface)
            SettingsPane(tab: state.tab, state: state)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: SettingsRoot.width)
        .frame(minHeight: SettingsRoot.shortest, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .nookWindow()
        let controller = NSHostingController(rootView: content)
        controller.safeAreaRegions = []
        let snapshot = NSWindow(contentViewController: controller)
        snapshot.styleMask = [.titled, .closable]
        snapshot.applyNookTitledChrome()
        snapshot.appearance = window.effectiveAppearance
        snapshot.isReleasedWhenClosed = false
        defer { snapshot.close() }
        controller.view.layoutSubtreeIfNeeded()
        snapshot.setContentSize(controller.view.fittingSize)
        try Snapshot.write(snapshot, to: url)
    }
}

@Observable
final class SettingsState {
    var tab = SettingsTab.general {
        didSet { titleChanged(tab.title) }
    }
    private(set) var summaries: [Engine.RootSummary]?
    private(set) var codeSummaries: [Engine.RootSummary] = []
    private(set) var indexSize: Int64 = 0
    private(set) var codeIndexSize: Int64 = 0
    var launchAtLogin = false
    var loginProblem: String?
    var checksForUpdates = false
    @ObservationIgnored let app: AppController
    @ObservationIgnored var selectTab: (SettingsTab) -> Void = { _ in }
    @ObservationIgnored var addFolders: () -> Void = {}
    @ObservationIgnored var addCodeFolders: () -> Void = {}
    /// The Settings window while it's open: confirmations show as its sheets.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var titleChanged: (String) -> Void = { _ in }

    init(app: AppController) {
        self.app = app
    }

    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var refreshPending = false

    var model: AppModel { app.model }

    func refresh() async {
        lastRefresh = Date()
        launchAtLogin = app.launchesAtLogin
        checksForUpdates = app.updates.automaticallyChecks
        indexSize = app.engine.indexSize
        codeIndexSize = app.engine.codeIndexSize
        codeSummaries = await app.engine.rootSummaries(code: true)
        summaries = await app.engine.rootSummaries()
    }

    /// The index changed: refresh the folder counts, at most every 2 s while files are being indexed.
    func statusChanged() {
        guard !refreshPending else { return }
        refreshPending = true
        let wait = max(0, 2 - Date().timeIntervalSince(lastRefresh))
        Task {
            try? await Task.sleep(for: .seconds(wait))
            refreshPending = false
            await refresh()
        }
    }

    /// Ready to be drawn (debug snapshots wait for this).
    var isLoaded: Bool { summaries != nil }
}

/// The sidebar beside the selected pane. The window takes the pane's height, at least what the sidebar needs and at
/// most what the screen has room for; a taller pane scrolls (a long list of folders ran it off the screen, Add
/// Folders… with it).
private struct SettingsRoot: View {
    @Bindable var state: SettingsState
    @State private var height: CGFloat?

    static let width: CGFloat = 780
    static let sidebarWidth: CGFloat = 200
    /// All ten panes in the sidebar, under the traffic lights, without scrolling.
    static let shortest: CGFloat = 560

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $state.tab)
                .frame(width: Self.sidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Theme.surface)
            ScrollView(.vertical) {
                SettingsPane(tab: state.tab, state: state)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(state.tab)   // each pane starts at its top
        }
        .frame(width: Self.width, height: min(max(height ?? Self.shortest, Self.shortest), Self.tallest))
    }

    /// The screen's room below the menu bar, less a margin.
    private static var tallest: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 800) - 80
    }
}

/// The panes by group, from `SettingsNav`: the selected one filled terracotta.
private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(SettingsNav.Group.allCases, id: \.self) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.rawValue.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.66)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(SettingsNav.panes(in: group)) { pane in
                        if let tab = SettingsTab(rawValue: pane.rawValue) {
                            SidebarItem(tab: tab, isSelected: selection == tab) { selection = tab }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 44)   // below the traffic lights
        .padding(.bottom, 18)
    }
}

private struct SidebarItem: View {
    let tab: SettingsTab
    let isSelected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            // 10-point sides, an 18-point icon column and an 8-point gap leave the label 130 points, room for
            // "Storage & Privacy" in semibold.
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .nookIcon(size: 15)
                    .foregroundStyle(isSelected ? Theme.onAccent : Theme.textSecondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.onAccent : Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Capsule().fill(isSelected ? Theme.accentFill : Theme.text.opacity(hovering ? 0.05 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One pane: its title in the display font above its cards.
private struct SettingsPane: View {
    let tab: SettingsTab
    let state: SettingsState

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(tab.title)
                .font(.nookDisplay(30))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            switch tab {
            case .general: GeneralSettings(state: state)
            case .folders: FolderSettings(state: state)
            case .code: CodeSettings(state: state)
            case .storage: StorageSettings(state: state)
            case .keyboardLock: KeyboardLockSettingsView(state: state)
            case .shelf: ShelfSettingsView(state: state)
            case .meetings: MeetingsSettingsView(state: state)
            case .clipboard: ClipboardSettingsView(state: state)
            case .ai: AISettingsView(state: state)
            case .duplicates: DuplicatesSettingsView(state: state)
            }
        }
        .padding(EdgeInsets(top: 28, leading: 32, bottom: 32, trailing: 32))
        .frame(width: SettingsRoot.width - SettingsRoot.sidebarWidth, alignment: .leading)
    }
}

// MARK: Pane parts

/// A pane's cards (`GroupCard`s), spaced as every pane spaces them.
struct SettingsCards<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A setting that's on or off: its switch is sage when on.
struct SettingToggle: View {
    let title: String
    var description: String?
    @Binding var isOn: Bool

    init(_ title: String, description: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.description = description
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, description: description) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.nookSwitch(showsLabel: false))
                .accessibilityLabel(title)
        }
    }
}

/// "Open code in", in Settings → Code and onboarding: the editors installed, then the file's default app.
struct CodeEditorSelect: View {
    @Binding var selection: String

    var body: some View {
        let editors = CodeEditor.installed + [CodeEditor.defaultApp]
        NookSelect("Open code in", selection: $selection, options: editors.map(\.id)) { id in
            editors.first { $0.id == id }?.name ?? CodeEditor.defaultApp.name
        }
    }
}

/// Settings' destructive confirmations. Return cancels, as it did when Remove had no key equivalent; Escape too.
extension ConfirmationSpec {
    static func removeFolder(_ path: String, files: Int) -> ConfirmationSpec {
        ConfirmationSpec(kind: .destructive, title: "Stop searching “\((path as NSString).lastPathComponent)”?",
                         body: "Its \(files.formatted()) files leave the index. Adding it back later indexes them again.",
                         primary: "Remove", defaultChoice: .secondary)
    }

    static func turnOffCodeSearch(indexSize: Int64) -> ConfirmationSpec {
        ConfirmationSpec(kind: .destructive, title: "Turn off code search?",
                         body: "The code index (\(bytes(indexSize))) is deleted. Turning it on again reads the code again.",
                         primary: "Turn Off", defaultChoice: .secondary)
    }

    static func removeCodeFolder(_ path: String, files: Int) -> ConfirmationSpec {
        ConfirmationSpec(kind: .destructive,
                         title: "Stop searching the code in “\((path as NSString).lastPathComponent)”?",
                         body: "Its \(files.formatted()) code files leave the code index.",
                         primary: "Remove", defaultChoice: .secondary)
    }
}

/// What went wrong with the last change, under the row it's about: a warning sign and the danger color, and read as
/// "Problem: …".
struct ProblemRow: View {
    let text: String

    var body: some View {
        CardRow(verticalPadding: 10) {
            Label {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.danger)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Problem: \(text)")
        }
    }
}

/// A read-only value at a row's trailing edge: "865 MB", "Google · Apache 2.0".
struct SettingValue: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
    }
}

/// A row of plain secondary text in a card, such as "No folders yet."
struct CardNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        CardRow(verticalPadding: 14) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A row that explains rather than sets something, behind a sage shield.
struct InfoRow: View {
    let text: String
    var icon: NookIcon = .shieldCheck

    var body: some View {
        CardRow(verticalPadding: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(nook: icon)
                    .nookIcon(size: 16)
                    .foregroundStyle(Theme.found)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A removable item's button: a ghost "−" with the label VoiceOver reads and the tooltip.
struct RemoveButton: View {
    let label: String
    let action: () -> Void

    init(_ label: String, action: @escaping () -> Void) {
        self.label = label
        self.action = action
    }

    var body: some View {
        NookIconButton(.circleMinus, label: label, size: .small, action: action)
    }
}

/// A folder in a card: its short location with Show in Finder, and a remove button.
struct FolderLocationRow: View {
    let url: URL
    let removeLabel: String
    let remove: () -> Void

    var body: some View {
        CardRow(verticalPadding: 10) {
            HStack(spacing: 10) {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                LocationLabel(path: url.path, showsIcon: false, reveal: true)
                Spacer(minLength: 8)
                RemoveButton(removeLabel, action: remove)
            }
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        SettingsCards {
            GroupCard {
                SettingRow("Search shortcut", description: "Opens the search panel from any app.") {
                    ShortcutRecorder(combo: state.model.hotkey, apply: { state.app.setHotkey($0) },
                                     listening: { state.app.hotkeyRecording($0) })
                }
                SettingToggle("Open Nookshaw when you log in", description: "So the shortcut always works.",
                              isOn: Binding(get: { state.launchAtLogin }, set: { on in
                                  state.loginProblem = state.app.setLaunchAtLogin(on)
                                  state.launchAtLogin = state.app.launchesAtLogin
                              }))
                if let problem = state.loginProblem {
                    ProblemRow(text: problem)
                }
            }
            if Updates.isConfigured {
                GroupCard("Updates") {
                    SettingToggle("Check for updates automatically",
                                  description: "Once a day Nookshaw asks GitHub for its newest version; nothing about "
                                      + "your files is sent. Updates install with one click.",
                                  isOn: Binding(get: { state.checksForUpdates }, set: { on in
                                      state.app.updates.automaticallyChecks = on
                                      state.checksForUpdates = on
                                  }))
                    SettingRow(state.model.updateAvailable.map { "Nookshaw \($0) is available" }
                               ?? "Nookshaw \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")") {
                        Button("Check Now") { state.app.updates.checkNow() }
                            .buttonStyle(.nook(.secondary))
                    }
                }
            }
            CommandLineToolSection(model: state.app.terminal.tool)
        }
    }
}

// MARK: Folders

private struct FolderSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        SettingsCards {
            GroupCard {
                IndexProgress(model: state.model) { state.app.engine.setPaused(!state.model.status.paused) }
            }
            GroupCard("Folders to search", addTitle: "Add Folders…", add: state.addFolders) {
                if let summaries = state.summaries {
                    if summaries.isEmpty {
                        CardNote("No folders yet. Add the ones Nookshaw should search.")
                    }
                    ForEach(summaries) { summary in
                        FolderStatusRow(summary: summary) { confirmRemoval(summary) }
                    }
                } else {
                    CardRow { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                }
            }
            GroupCard("Skip", addTitle: "Skip a Folder…", add: skipFolder,
                      footnote: "Nookshaw only reads pictures, PDFs, documents (txt, md, rtf, docx, odt, html), audio and "
                          + "video here; code is read only in the code folders (the Code pane). Keys, certificates and "
                          + "password files are never read, nor are hidden folders like ~/.ssh.") {
                ForEach(state.model.settings.excludedFolders, id: \.path) { folder in
                    FolderLocationRow(url: folder, removeLabel: "Search \(folder.lastPathComponent) again") {
                        state.app.setExcluded(state.model.settings.excludedFolders.filter { $0 != folder })
                    }
                }
                if state.model.settings.excludedFolders.isEmpty {
                    CardNote("No folders skipped. Code projects, app bundles and caches are skipped anyway (code has "
                             + "its own pane).")
                }
                SettingRow("Skip file types") {
                    TypeExclusions(types: state.model.settings.excludedTypes) { state.app.setExcludedTypes($0) }
                }
            }
            GroupCard("When to index") {
                SettingToggle(AppSettings.batteryTitle, description: AppSettings.batteryDetail,
                              isOn: Binding(get: { state.model.settings.indexOnBattery },
                                            set: { state.app.setIndexOnBattery($0) }))
                SettingToggle("Index only at set hours",
                              description: "Files are read only between these times, and what changed meanwhile is "
                                  + "picked up when they begin. Search works all day.",
                              isOn: Binding(get: { state.model.settings.indexHoursOn }, set: { on in
                                  state.app.setIndexHours(on: on, hours: state.model.settings.indexHours)
                              }))
                if state.model.settings.indexHoursOn {
                    SettingRow("From") {
                        HStack(spacing: 6) {
                            DatePicker("From", selection: time(\.start), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            Text("to").foregroundStyle(Theme.textSecondary)
                            DatePicker("To", selection: time(\.end), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                        }
                    }
                }
            }
        }
        .onChange(of: state.model.status) { state.statusChanged() }
    }

    private func skipFolder() {
        state.app.pickFolders(for: state.window ?? NSApp.keyWindow, prompt: "Skip") { folders in
            guard !folders.isEmpty else { return }
            state.app.setExcluded(state.model.settings.excludedFolders
                + folders.filter { !state.model.settings.excludedFolders.contains($0) })
        }
    }

    private func confirmRemoval(_ summary: Engine.RootSummary) {
        Confirm.ask(.removeFolder(summary.path, files: summary.files), in: state.window) { answer in
            guard answer.confirmed else { return }
            state.app.removeFolder(URL(fileURLWithPath: summary.path))
            Task { await state.refresh() }
        }
    }

    /// One end of the set hours, as a time of day for a date picker.
    private func time(_ end: KeyPath<IndexHours, Int>) -> Binding<Date> {
        Binding(get: {
            let minute = state.model.settings.indexHours[keyPath: end]
            return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let hours = state.model.settings.indexHours
            state.app.setIndexHours(on: true, hours: end == \IndexHours.start ? IndexHours(start: minute, end: hours.end)
                                                                              : IndexHours(start: hours.start, end: minute))
        })
    }
}

/// Extensions typed as "heic, txt": applied on Return or when the field loses focus.
private struct TypeExclusions: View {
    let types: [String]
    let apply: (String) -> Void
    @State private var text = ""

    var body: some View {
        NookTextField("Extensions", text: $text, prompt: "e.g. heic, txt", onSubmit: { apply(text) },
                      onFocusChange: { now in if !now { apply(text) } })
            .frame(width: 220)
            .onAppear { text = types.joined(separator: ", ") }
            .onChange(of: types) { _, now in text = now.joined(separator: ", ") }
    }
}

/// The status row: what the index is doing, how much of it is searchable, and Pause/Resume.
private struct IndexProgress: View {
    let model: AppModel
    let togglePause: () -> Void

    var body: some View {
        CardRow(verticalPadding: 14) {
            HStack(alignment: .center, spacing: Theme.space(4)) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.statusLine)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if let progress = model.progress {
                        NookProgressBar(value: progress, label: model.statusLine)
                    }
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.hasFolders {
                    Button(action: togglePause) {
                        Label { Text(model.status.paused ? "Resume" : "Pause") } icon: {
                            Image(nook: model.status.paused ? .play : .pause).nookIcon(size: 11)
                        }
                    }
                    .buttonStyle(.nook(.secondary))
                }
            }
        }
    }

    /// "357 of 365 files searchable · 8 waiting · 2 long files to finish"
    private var detail: String {
        let status = model.status
        var text = "\(status.searchable.formatted()) of \(status.files.formatted()) files searchable"
        if status.pending > 0 { text += " · \(status.pending.formatted()) waiting" }
        if status.unfinished > 0 {
            text += " · \(status.unfinished.formatted()) long \(status.unfinished == 1 ? "file" : "files") to finish"
        }
        if model.download.isActive { text += " · model \(model.download.progressText)" }
        return text
    }
}

/// A searched folder: its name, short location and what it holds, then "n of m" indexed and Remove.
private struct FolderStatusRow: View {
    let summary: Engine.RootSummary
    let remove: () -> Void

    var body: some View {
        let name = (summary.path as NSString).lastPathComponent
        CardRow(verticalPadding: 12) {
            HStack(alignment: .center, spacing: 14) {
                Image(nook: .folder)
                    .nookIcon(size: 20)
                    .foregroundStyle(Theme.found)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.sageFill))
                    .opacity(summary.missing ? 0.5 : 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if summary.missing || summary.unreadable {
                            NookTag(summary.missing ? "Not connected" : "No access", style: .accent)
                        }
                        if summary.unreadable {
                            Button("Allow in Settings…", action: openFolderPrivacySettings)
                                .buttonStyle(.nook(.ghost, size: .small))
                        }
                    }
                    LocationLabel(path: summary.path, showsIcon: false, reveal: !summary.missing)
                    if !summary.kinds.isEmpty {
                        KindCounts(counts: summary.kinds)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    if summary.missing || summary.unreadable {
                        Text("Kept for when it's back")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        NookTag("\(summary.indexed.formatted()) of \(summary.files.formatted())", style: .accent2,
                                label: "\(summary.indexed.formatted()) of \(summary.files.formatted()) indexed")
                    }
                    if !states.isEmpty {
                        Text(states)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .fixedSize()
                RemoveButton("Remove \(name)", action: remove)
                    .help("Stop searching this folder")
            }
        }
    }

    private var states: String {
        [summary.pending > 0 ? "\(summary.pending.formatted()) waiting" : nil,
         summary.unfinished > 0
            ? "\(summary.unfinished.formatted()) long \(summary.unfinished == 1 ? "file" : "files") to finish" : nil,
         summary.skipped > 0 ? "\(summary.skipped.formatted()) skipped" : nil,
         summary.failed > 0 ? "\(summary.failed.formatted()) couldn't be read" : nil].compactMap { $0 }
            .joined(separator: " · ")
    }
}

// MARK: Storage & Privacy

private struct StorageSettings: View {
    let state: SettingsState

    var body: some View {
        SettingsCards {
            GroupCard("Search model") {
                SettingRow("EmbeddingGemma 2") { SettingValue("Google · Apache 2.0 · 865 MB") }
                SettingRow("Status") {
                    HStack(spacing: 8) {
                        if state.model.download.isReady {
                            NookTag("Downloaded", style: .accent2, icon: .check)
                        } else {
                            SettingValue(state.model.download.progressText)
                        }
                        switch state.model.download.phase {
                        case .needed, .failed:
                            Button("Download") { state.model.download.start() }
                                .buttonStyle(.nook(.primary, size: .small))
                            Button("Use Files…") { state.model.download.chooseFiles(for: state.window ?? NSApp.keyWindow) }
                                .buttonStyle(.nook(.secondary, size: .small))
                        default:
                            EmptyView()
                        }
                    }
                }
                SettingRow("Location") {
                    LocationLabel(path: state.model.settings.modelsDirectory.path, showsIcon: false, reveal: true)
                }
                if !state.model.download.isReady {
                    SettingRow("Can't reach Hugging Face?",
                               description: "Download the two files on another network and click Use Files… to choose "
                                   + "them. Nookshaw checks them before it uses them.") {
                        Button("Copy Links") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ModelDownload.links, forType: .string)
                        }
                        .buttonStyle(.nook(.secondary, size: .small))
                        .help("Copies the addresses of the two files")
                    }
                }
            }
            GroupCard("Index") {
                SettingRow("Size on disk") { SettingValue(bytes(state.indexSize)) }
                if state.model.hasCode {
                    SettingRow("Code index") { SettingValue(bytes(state.codeIndexSize)) }
                }
                SettingRow("Location") {
                    LocationLabel(path: state.model.settings.indexDirectory.path, showsIcon: false, reveal: true)
                }
            }
            GroupCard("Privacy",
                      footnote: "Nookshaw \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · "
                          + "EmbeddingGemma 2 by Google (Apache 2.0), run by llama.cpp (MIT).") {
                InfoRow(text: "Nookshaw reads the folders you choose and keeps what it learns in its index, on this Mac. "
                        + "It goes online only to download its model, once, and to check for updates (General), "
                        + "which sends nothing about your files.")
            }
        }
    }
}

// MARK: Code

/// Code search: its folders and how far along their index is, the editor results open in, and turning it off.
private struct CodeSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        SettingsCards {
            GroupCard {
                InfoRow(text: "Find code by what it does, or by a name in it: type code: in the search panel, as in "
                        + "“code: retry with backoff”. Code has an index of its own, and it never shows up in other "
                        + "searches.")
                if state.model.hasCode {
                    CardRow(verticalPadding: 14) {
                        HStack(spacing: Theme.space(4)) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(state.model.codeStatusLine)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                if let indexing = state.model.status.code.indexing, indexing.total > 0 {
                                    NookProgressBar(value: Double(indexing.done), total: Double(indexing.total),
                                                    label: state.model.codeStatusLine)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            SettingValue(bytes(state.codeIndexSize))
                        }
                    }
                }
            }
            GroupCard("Code folders", addTitle: state.model.hasCode ? "Add Folders…" : "Choose Code Folders…",
                      add: state.addCodeFolders) {
                if state.codeSummaries.isEmpty {
                    CardNote("No code folders yet. Add the folders that hold your projects.")
                }
                ForEach(state.codeSummaries) { summary in
                    FolderStatusRow(summary: summary) { confirmRemoval(summary) }
                }
            }
            GroupCard(footnote: "The code index keeps your code's text on this Mac, as the main index keeps your "
                          + "documents'. It skips what git ignores, vendored and generated code, data files, and "
                          + "anything that looks like a key or a password.") {
                SettingRow("Open code in", description: "A result opens there at the line that matched. Space shows the "
                               + "whole file in Quick Look.") {
                    CodeEditorSelect(selection: Binding(get: { CodeEditor.current.id },
                                                        set: { state.app.setCodeEditor($0) }))
                }
                if state.model.hasCode {
                    SettingRow("Turn off code search",
                               description: "Deletes the code index (\(bytes(state.codeIndexSize))).") {
                        Button("Turn Off…", action: confirmTurnOff)
                            .buttonStyle(.nook(.secondary))
                    }
                }
            }
        }
        .onChange(of: state.model.status) { state.statusChanged() }
    }

    private func confirmTurnOff() {
        Confirm.ask(.turnOffCodeSearch(indexSize: state.codeIndexSize), in: state.window) { answer in
            guard answer.confirmed else { return }
            state.app.applyCodeFolders([], excluded: [])
            Task { await state.refresh() }
        }
    }

    private func confirmRemoval(_ summary: Engine.RootSummary) {
        Confirm.ask(.removeCodeFolder(summary.path, files: summary.files), in: state.window) { answer in
            guard answer.confirmed else { return }
            state.app.removeCodeFolder(URL(fileURLWithPath: summary.path))
            Task { await state.refresh() }
        }
    }
}

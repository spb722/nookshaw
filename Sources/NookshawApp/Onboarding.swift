import AppKit
import NookshawKit
import Observation
import SwiftUI

/// First launch: Welcome, then four steps: which folders to search (with how long the first pass takes), code search
/// when there are folders with code on the Mac (it stays off unless you turn it on there), the hotkey (try it), and
/// ready. The model downloads from Get Started on, shown in the footer of every later step, and the chosen folders
/// start indexing as soon as you continue past them. Start Searching ends with the search panel open.
final class OnboardingController: NSObject, NSWindowDelegate {
    let state: OnboardingState
    private unowned let app: AppController
    private var window: NSWindow?

    init(app: AppController) {
        self.app = app
        state = OnboardingState(app: app)
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        app.present(window)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: OnboardingView.size.width,
                                                  height: OnboardingView.size.height),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.applyNookTitledChrome()
        window.isMovableByWindowBackground = true
        window.title = "Welcome to Nookshaw"
        window.isReleasedWhenClosed = false
        window.delegate = self
        state.close = { [weak self] in self?.close() }
        window.contentView = NSHostingView(rootView: OnboardingView(state: state))
        window.center()
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        state.leaving()
        window?.contentView = nil
        window = nil
        app.onboardingClosed()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }
}

@Observable
final class OnboardingState {
    enum Step: Int, CaseIterable {
        case welcome, folders, code, shortcut, ready
    }

    private(set) var step = Step.welcome
    /// The folders to search, with their estimates and subfolders; applied on Continue.
    let folders: FolderChoices
    /// Code search's folders, offered when the Mac has folders with code (`CodeFolders`); applied on Continue when
    /// `searchCode` is on.
    let codeFolders: FolderChoices
    var searchCode = false {
        didSet { if searchCode { codeFolders.startEstimates() } }
    }
    /// You pressed the hotkey on the shortcut step.
    private(set) var hotkeyWorked = false
    var launchAtLogin: Bool
    var indexOnBattery: Bool
    /// File types to skip as typed ("heic, txt"): applied on Return, and on Continue (a click there doesn't end the
    /// field's editing).
    var skippedTypesText: String
    @ObservationIgnored let app: AppController
    @ObservationIgnored var close: () -> Void = {}

    init(app: AppController) {
        self.app = app
        let settings = app.model.settings
        let candidates = Self.candidates()
        let chosen = settings.roots
        let selection = FolderSelection(chosen: (chosen.isEmpty ? candidates : chosen).map(\.path),
                                        skipped: settings.excludedFolders.map(\.path))
        // A chosen subfolder of a folder listed shows in that folder's list, not as a folder of its own.
        let others = chosen.filter { root in
            !candidates.contains { $0.path == root.path || $0.path == FolderSelection.parent(root.path) }
        }
        folders = FolderChoices(rows: candidates + others, selection: selection, types: settings.excludedTypes)
        let codeCandidates = CodeFolders.candidates(searched: [])
        codeFolders = FolderChoices(rows: codeCandidates,
                                    selection: FolderSelection(chosen: settings.codeRoots.isEmpty
                                                                   ? codeCandidates.map(\.path)
                                                                   : settings.codeRoots.map(\.path)),
                                    types: [], code: true)
        searchCode = !settings.codeRoots.isEmpty
        launchAtLogin = app.launchesAtLogin || app.suggestsLaunchAtLogin
        indexOnBattery = settings.indexOnBattery
        skippedTypesText = settings.excludedTypes.joined(separator: ", ")
    }

    var model: AppModel { app.model }
    var download: ModelDownload { app.download }

    /// The steps this Mac gets: code search's only when there's code to offer.
    var steps: [Step] {
        Step.allCases.filter { $0 != .code || !codeFolders.rows.isEmpty }
    }

    /// The folders it offers: the usual home folders that exist, or `-onboardingLocations a:b:c` (tests point it at
    /// the testbed, never at real folders).
    static func candidates() -> [URL] {
        if let list = UserDefaults.standard.string(forKey: "onboardingLocations") {
            return list.split(separator: ":").map { AppSettings.folderURL(String($0)) }
        }
        // A dev or test run (its own defaults suite) never offers, and so never estimates, the real home folders.
        if UserDefaults.standard.string(forKey: "defaultsSuite") != nil {
            log("onboarding: no -onboardingLocations in a dev run, so no folders are offered")
            return []
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]
            .map { AppSettings.folderURL(home.appendingPathComponent($0).path) }
            .filter(AppSettings.isFolder)
    }

    // MARK: Steps

    func next() {
        switch step {
        case .welcome:
            download.start()   // the go-ahead for the one download
            go(to: .folders)
        case .folders:
            // Indexing starts now (file names first; meaning once the model is in), while you set up the rest.
            folders.setTypes(skippedTypesText)
            app.applyFolders(folders.roots, excluded: folders.skipped, types: folders.types)
            go(to: steps.contains(.code) ? .code : .shortcut)
        case .code:
            if searchCode, !codeFolders.roots.isEmpty {
                app.applyCodeFolders(codeFolders.roots, excluded: codeFolders.skipped)
            } else if !searchCode, model.hasCode {
                app.applyCodeFolders([], excluded: [])
            }
            go(to: .shortcut)
        case .shortcut:
            go(to: .ready)
        case .ready:
            finish()
        }
    }

    func back() {
        guard let index = steps.firstIndex(of: step), index > 0 else { return }
        go(to: steps[index - 1])
    }

    func go(to step: Step) {
        self.step = step
        app.hotkeyTester = step == .shortcut ? { [weak self] in self?.hotkeyWorked = true } : nil
        if step == .folders { folders.startEstimates() }
    }

    func finish() {
        if indexOnBattery != model.settings.indexOnBattery { app.setIndexOnBattery(indexOnBattery) }
        if launchAtLogin != app.launchesAtLogin { _ = app.setLaunchAtLogin(launchAtLogin) }
        log("onboarding: done (\(model.settings.roots.count) folders, login item \(launchAtLogin ? "on" : "off"), "
            + "battery \(indexOnBattery ? "on" : "off")); opening the search panel")
        close()
        app.panel.show()
    }

    /// The shortcut step's Try it now: opens the search panel, as the hotkey would.
    func tryPanel() {
        log("onboarding: try it now opens the search panel")
        app.panel.show()
    }

    /// The window is closing (Done or its close button).
    func leaving() {
        app.hotkeyTester = nil
    }

    // MARK: Folders (applied on Continue, from the first pass on; Settings has the same for later)

    func addFolders(from window: NSWindow?) {
        app.pickFolders(for: window) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.folders.add(picked)
        }
    }

    func skipFolders(from window: NSWindow?) {
        app.pickFolders(for: window, prompt: "Skip") { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.folders.skip(picked)
        }
    }

    /// The step has what it needs to be drawn (debug snapshots wait for this).
    var isLoaded: Bool {
        switch step {
        case .folders: folders.estimatesDone
        case .code: !searchCode || codeFolders.estimatesDone
        default: true
        }
    }

    func addCodeFolders(from window: NSWindow?) {
        app.pickFolders(for: window) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.codeFolders.add(picked)
        }
    }
}

// MARK: Views

struct OnboardingView: View {
    /// Below the 28-point titlebar, so the whole window is the mock's 680 × 600.
    static let size = CGSize(width: 680, height: 572)
    @Bindable var state: OnboardingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // The outgoing and incoming steps overlap here while they animate, so neither squashes the other and the
            // footer stays put.
            ZStack(alignment: .topLeading) {
                Group {
                    switch state.step {
                    case .welcome: WelcomeStep()
                    case .folders: FoldersStep(state: state)
                    case .code: CodeStep(state: state)
                    case .shortcut: ShortcutStep(state: state)
                    case .ready: ReadyStep(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(state.step)
                // Each step slides in from the side; with Reduce Motion it just appears.
                .transition(reduceMotion ? .identity : .asymmetric(insertion: .opacity.combined(with: .offset(x: 24)),
                                                                    removal: .opacity))
            }
            .padding(.horizontal, 48)
            .padding(.top, 54)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.step)
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height, maxHeight: .infinity)
        // The steps run up under the transparent titlebar, as the backdrop does.
        .ignoresSafeArea()
        .background(alignment: .topLeading) { Backdrop(step: state.step) }
        .nookWindow()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if state.step == .welcome {
                Image(nook: .shieldCheck)
                    .nookIcon(size: 18)
                    .foregroundStyle(Theme.found)
                    .accessibilityHidden(true)
                Text("Everything stays on this Mac. One \(roughBytes(Double(state.download.total))) model download, then fully "
                     + "offline.")
                    .font(.system(size: 13))
                    .foregroundStyle(Onboarding.bodyText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                DownloadStatus(download: state.download)
                    .layoutPriority(-1)
                Spacer(minLength: 8)
                // A failed download needs the room for its message and buttons.
                if !downloadFailed && (state.step == .folders || state.step == .code && state.searchCode) {
                    Text(state.step == .code ? codeSummary : foldersSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Button("Back") { state.back() }
                    .buttonStyle(.nook(.ghost))
            }
            Button(continueTitle) { state.next() }
                .buttonStyle(.nook(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(state.step == .folders && state.folders.roots.isEmpty)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 72)
        .background(Theme.surface)
    }

    private var downloadFailed: Bool {
        if case .failed = state.download.phase { true } else { false }
    }

    private var continueTitle: String {
        switch state.step {
        case .welcome: "Get Started"
        case .folders, .code, .shortcut: "Continue"
        case .ready: "Start Searching"
        }
    }

    private var codeSummary: String {
        guard !state.codeFolders.roots.isEmpty else { return "Check the folders with your code" }
        guard state.codeFolders.estimatesDone else { return "Looking at your code…" }
        let seconds = state.codeFolders.totalSeconds
        return (seconds < 1 ? "Under a second" : "About \(roughDuration(seconds))")
            + ", \(roughBytes(state.codeFolders.totalBytes))"
    }

    private var foldersSummary: String {
        guard !state.folders.roots.isEmpty else { return "Choose at least one folder" }
        guard state.folders.estimatesDone else { return "Looking at your folders…" }
        return "First pass: about \(roughDuration(state.folders.totalSeconds))"
    }
}

/// The soft circles behind Welcome (terracotta and sage, top right) and Ready (sage, bottom left).
private struct Backdrop: View {
    let step: OnboardingState.Step

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch step {
            case .welcome:
                Circle().fill(Onboarding.accentWash)
                    .frame(width: 360, height: 360)
                    .offset(x: OnboardingView.size.width - 240, y: -120)
                Circle().fill(Onboarding.sageWash)
                    .frame(width: 120, height: 120)
                    .offset(x: OnboardingView.size.width - 160, y: 150)
            case .ready:
                Circle().fill(Onboarding.sageWash)
                    .frame(width: 260, height: 260)
                    .offset(x: -80, y: OnboardingView.size.height - 320)
            default:
                EmptyView()
            }
        }
        .frame(width: OnboardingView.size.width, height: OnboardingView.size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// The few tints these screens use that the theme's roles don't name: the mock's 200 washes and sage icon tiles, as
/// light-and-dark pairs from the palette.
private enum Onboarding {
    static let accentWash = pair(Palette.terracotta[200], Palette.terracotta[400].opacity(0.12), "onboardingAccentWash")
    static let sageWash = pair(Palette.sage[200], Palette.sage[400].opacity(0.12), "onboardingSageWash")
    static let sageTile = pair(Palette.sage[200], Palette.sage[400].opacity(0.2), "onboardingSageTile")
    static let sageIcon = pair(Palette.sage[800], Palette.sage[200], "onboardingSageIcon")
    /// The mock's neutral-800 for the welcome lines and notes, a step deeper than `textSecondary` in light.
    static let bodyText = pair(Palette.neutral[800], Palette.neutral[400], "onboardingBodyText")
    /// "Try it now": sage-700 in light, sage-300 in dark.
    static let sageLink = pair(Palette.sage[700], Palette.sage[300], "onboardingSageLink")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}

/// A step's heading: "Step 1 of 4" in terracotta, the title in the display face, and a line under it.
private struct StepHeader: View {
    let state: OnboardingState
    let title: String
    let detail: String
    /// The mock caps only the code step's line; the others run the window's width.
    var detailWidth: CGFloat = .infinity

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(progress)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accentText)
            Text(title)
                .font(.nookDisplay(36))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            Text(detail)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: detailWidth, alignment: .leading)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Welcome isn't counted: the steps after it are "Step 1 of 4" on (3 when there's no code to offer, unless a debug
    /// run opens the code step anyway).
    private var progress: String {
        StepProgress(state.step, all: OnboardingState.Step.allCases, shown: state.steps).text
            + (state.step == .code ? " · optional" : "")
    }
}

/// The model download, small: a sage "Model ready" tag, or "Downloading the model · 42% · about 1 min left".
struct DownloadStatus: View {
    let download: ModelDownload

    var body: some View {
        HStack(spacing: 7) {
            switch download.phase {
            case .ready:
                NookTag("Model ready", style: .accent2, icon: .check)
            case .failed(let message):
                Image(nook: .info).nookIcon(size: 13).foregroundStyle(Theme.danger)
                // Two lines, and the whole message on hover when it's longer still.
                Text(message)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(message)
                Button("Try Again") { download.start() }
                    .buttonStyle(.nook(.secondary, size: .small))
                Button("Use Files…") { download.chooseFiles(for: NSApp.keyWindow) }
                    .buttonStyle(.nook(.ghost, size: .small))
                    .help("Downloaded the model's two files somewhere else? Choose them here.")
            case .needed:
                Image(nook: .download).nookIcon(size: 13)
                Text("Model not downloaded").lineLimit(1)
                Button("Download") { download.start() }
                    .buttonStyle(.nook(.secondary, size: .small))
            default:
                NookProgressBar(value: download.fraction, label: "Downloading the model")
                    .frame(width: 64)
                Text("Downloading the model · \(download.progressText)")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
    }
}

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            NookAppMark(size: 72)
            VStack(alignment: .leading, spacing: 10) {
                // Two lines a type size apart (the mock's line-height 1): `lineSpacing` can't go below the font's own.
                VStack(alignment: .leading, spacing: 0) {
                    Text("Describe it.").frame(height: 46)
                    Text("Dig it up.").frame(height: 46)
                }
                .font(.nookDisplay(48))
                .foregroundStyle(Theme.text)
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Describe it. Dig it up.")
                .accessibilityAddTraits(.isHeader)
                Text("Nookshaw finds your files by what's in them, in your own words.")
                    .font(.system(size: 16))
                    .foregroundStyle(Onboarding.bodyText)
                    .frame(maxWidth: 420, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 14) {
                Capability(icon: .scan, title: "Screenshots and photos",
                           example: "“that payment error”, “the zebra”, “whiteboard from Tuesday”")
                Capability(icon: .fileText, title: "PDFs and documents",
                           example: "“the clause about pets in the lease”, “flight receipt”")
                Capability(icon: .audioLines, title: "Moments inside audio and video",
                           example: "“where they talk about sleep”, “the part with the drums”")
            }
        }
    }
}

private struct Capability: View {
    let icon: NookIcon
    let title: String
    let example: String

    var body: some View {
        HStack(spacing: 14) {
            Image(nook: icon)
                .nookIcon(size: 19)
                .foregroundStyle(Onboarding.sageIcon)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Onboarding.sageTile))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Text(example).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FoldersStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepHeader(state: state, title: "What should Nookshaw search?",
                       detail: "Pick folders, or open one to choose subfolders. Change it anytime in Settings.")
            ScrollView {
                VStack(spacing: 6) {
                    FolderList(choices: state.folders, addTitle: "Add Folder…") {
                        state.addFolders(from: NSApp.keyWindow)
                    }
                    SkipChoices(state: state)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Note(text: "macOS will ask before Nookshaw reads Desktop, Documents and Downloads. Nookshaw only reads: "
                     + "it never changes, moves or uploads files.")
                .padding(.bottom, 18)
        }
    }
}

/// A small aside with an info icon, under a step's choices.
private struct Note: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(nook: .info).nookIcon(size: 13).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Folders and file types to leave out, before the first pass reads anything. Folded away unless something is set.
private struct SkipChoices: View {
    @Bindable var state: OnboardingState
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(nook: .chevronRight)
                        .nookIcon(size: 12)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("Skip some folders or file types")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                GroupCard(footnote: "Code, keys, certificates, hidden folders, app bundles and caches are always "
                              + "skipped.") {
                    ForEach(state.folders.selection.effectiveSkips, id: \.self) { folder in
                        CardRow(verticalPadding: 8) {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: folder))
                                    .resizable()
                                    .frame(width: 16, height: 16)
                                Text(tildePath(folder)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                NookIconButton(.circleMinus, label: "Search this folder again", size: .small) {
                                    state.folders.unskip(folder)
                                }
                            }
                            .font(.system(size: 13))
                        }
                    }
                    CardRow(verticalPadding: 10) {
                        HStack(spacing: 10) {
                            Button {
                                state.skipFolders(from: NSApp.keyWindow)
                            } label: {
                                Label { Text("Skip a Folder…") } icon: { Image(nook: .plus).nookIcon(size: 11) }
                            }
                            .buttonStyle(.nook(.secondary, size: .small))
                            Spacer(minLength: 8)
                            Text("File types").font(.system(size: 13))
                            PillField("e.g. heic, txt", text: $state.skippedTypesText, icon: .fileX) {
                                state.folders.setTypes(state.skippedTypesText)
                            }
                            .frame(width: 200)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            expanded = !state.folders.selection.effectiveSkips.isEmpty || !state.folders.types.isEmpty
        }
    }
}

/// Code search, if you want it: a switch (off until you turn it on), then the folders with code, each opening to its
/// repos with how long reading them takes and the room their index needs, and the editor results open in.
private struct CodeStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepHeader(state: state, title: "Search your code too?",
                       detail: "Find code by what it does. Code gets its own index and never mixes into other "
                           + "searches.", detailWidth: 520)
            CodeExample()
            GroupCard {
                OnboardingToggle("Search my code", description: "Off unless you turn it on. Later: Settings → Code.",
                                 isOn: $state.searchCode)
            }
            if state.searchCode {
                ScrollView {
                    VStack(spacing: 6) {
                        FolderList(choices: state.codeFolders, addTitle: "Add Folder…") {
                            state.addCodeFolders(from: NSApp.keyWindow)
                        }
                        CodeFolderNote().padding(.top, 4)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack {
                    Text("Open code in")
                    CodeEditorSelect(selection: Binding(get: { CodeEditor.current.id },
                                                        set: { state.app.setCodeEditor($0) }))
                    Spacer()
                }
                .font(.system(size: 13))
                .padding(.bottom, 12)
            }
            Spacer(minLength: 0)
        }
    }
}

/// What a code search looks like in the panel: `code:` and a description, drawn like the search field.
private struct CodeExample: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(nook: .search).nookIcon(size: 17).foregroundStyle(Theme.accent)
            NookTag("code:", style: .accent)
            Text("retry with backoff").font(.system(size: 16)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
        .background(Capsule().fill(Theme.surfaceRaised))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("For example, code: retry with backoff")
    }
}

private struct ShortcutStep: View {
    let state: OnboardingState
    @State private var changing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeader(state: state, title: "Open it from anywhere",
                       detail: "Press the shortcut in any app, describe the file, press Return.")
            HStack(spacing: 16) {
                Group {
                    if let hotkey = state.model.hotkey {
                        Keycaps(caps: hotkey.caps, size: 22, height: 56)
                    } else {
                        Text("No shortcut set")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).fill(Theme.surface))
                // The mock's pair of text links: sage "Try it now" over an underlined terracotta "Change shortcut".
                VStack(alignment: .leading, spacing: 8) {
                    Button("Try it now") { state.tryPanel() }
                        .buttonStyle(OnboardingLink(color: Onboarding.sageLink, size: 14, weight: .semibold))
                        .help("Opens the search panel")
                    Button("Change shortcut") { changing = true }
                        .buttonStyle(OnboardingLink(color: Theme.accentText, size: 13, underline: true))
                        .popover(isPresented: $changing, arrowEdge: .bottom) {
                            ShortcutRecorder(combo: state.model.hotkey, apply: { state.app.setHotkey($0) },
                                             listening: { state.app.hotkeyRecording($0) }, capSize: 16)
                                .padding(16)
                        }
                }
            }
            Group {
                if state.hotkeyWorked {
                    Label { Text("That's it. It works from any app.") } icon: { Image(nook: .circleCheck) }
                        .foregroundStyle(Theme.found)
                }
            }
            .font(.system(size: 13, weight: .medium))
            VStack(alignment: .leading, spacing: 10) {
                Text("In the search panel")
                    .textCase(.uppercase)
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                KeyTip(caps: ["↩"], text: "Open the file")
                KeyTip(caps: ["⌘", "↩"], text: "Show it in Finder")
                KeyTip(caps: ["Space"], text: "Quick Look the selected result")
                KeyTip(caps: ["⌘", "C"], text: "Copy the file to paste anywhere")
                KeyTip(caps: ["esc"], text: "Close")
            }
            .padding(.vertical, 18)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
        }
    }
}

private struct KeyTip: View {
    let caps: [String]
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Keycaps(caps: caps, size: 14, height: 26)
                .frame(width: 104, alignment: .leading)
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Keycaps.spoken(caps)), \(text)")
    }
}

private struct ReadyStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(nook: .check)
                .nookIcon(size: 36, weight: .heavy)
                .foregroundStyle(Theme.ground)
                .frame(width: 72, height: 72)
                .background(Circle().fill(Theme.accent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("You're all set")
                    .font(.nookDisplay(40))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(progressNote)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 500, alignment: .leading)
            }
            GroupCard {
                OnboardingToggle("Open Nookshaw when you log in", description: "So the shortcut always works.",
                                 isOn: $state.launchAtLogin)
                OnboardingToggle(AppSettings.batteryTitle, description: AppSettings.batteryDetail,
                                 isOn: $state.indexOnBattery)
            }
            HStack(spacing: 10) {
                NookMark().frame(width: 12)
                Text("Nookshaw lives in the menu bar; the mark fills as indexing runs.")
            }
            .font(.system(size: 13))
            .foregroundStyle(Onboarding.bodyText)
        }
    }

    private var progressNote: String {
        let seconds = state.folders.totalSeconds, later = state.folders.totalLaterSeconds
        let time = seconds > 0 ? " (about \(roughDuration(seconds)) on this Mac)" : ""
        let rest = later >= 30 ? " Long PDFs and documents get their first pages in that time, and the rest "
            + "afterwards (about \(roughDuration(later)) more)." : ""
        if state.download.isReady {
            return "Nookshaw is reading your folders\(time), newest files first. Search right away; results fill "
                + "in as it goes." + rest
        }
        return "Nookshaw starts reading your folders\(time), newest files first, once the model has downloaded "
            + "(\(state.download.progressText)). Until then, search finds files by name." + rest
    }
}

/// A switch in an onboarding card, at the mock's onboarding scale (15 bold over 13, 16 points of padding) rather than
/// Settings' macOS density.
private struct OnboardingToggle: View {
    let title: String
    let description: String
    @Binding var isOn: Bool

    init(_ title: String, description: String, isOn: Binding<Bool>) {
        self.title = title
        self.description = description
        _isOn = isOn
    }

    var body: some View {
        CardRow(verticalPadding: 16) {
            HStack(alignment: .center, spacing: Theme.space(4)) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(description)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Toggle(title, isOn: $isOn)
                    .toggleStyle(.nookSwitch(showsLabel: false))
                    .accessibilityLabel(title)
                    .fixedSize()
            }
        }
    }
}

/// A text link: no pill, the label in `color`, dimmed while pressed, underlined when `underline`.
private struct OnboardingLink: ButtonStyle {
    let color: Color
    var size: CGFloat
    var weight: Font.Weight = .regular
    var underline = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: weight))
            .underline(underline, color: color)
            .foregroundStyle(color)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

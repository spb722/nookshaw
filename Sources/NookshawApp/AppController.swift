import AppKit
import NookshawKit
import ServiceManagement

/// Owns the app's parts (engine, model download, hotkey, panel, windows, menu) and carries out what they ask for:
/// new folders, a new hotkey, the login item, which window to show.
final class AppController {
    /// `-debugOffscreen YES`: windows and the panel are built and drawn but never shown, and the app never activates,
    /// so snapshot tests don't take the keyboard from whoever is using the Mac.
    static let offscreen = UserDefaults.standard.bool(forKey: "debugOffscreen")

    let model: AppModel
    let engine: Engine
    let download: ModelDownload
    let hotkeys = HotkeyCenter()
    let updates: Updates
    private let power: PowerPolicy
    private let schedule: IndexSchedule
    private(set) var panel: SearchPanelController!
    private(set) var searchWindow: SearchWindowController!
    private(set) var settingsWindow: SettingsWindowController!
    private(set) var statusMenu: StatusMenuController!
    private(set) var onboarding: OnboardingController?
    private var observers: [NSObjectProtocol] = []
    /// Set while onboarding's shortcut step waits for you to try the hotkey: a press goes there, not to the panel.
    var hotkeyTester: (() -> Void)?
    /// What each named hotkey does, kept so `setHotkey(_:for:)` can register a new combination for it.
    private var hotkeyActions: [HotkeyName: () -> Void] = [:]
    /// Features' windows that keep the Dock icon while one is open (`windowClosed`): each adds a check for its own.
    var featureWindowsOpen: [() -> Bool] = []
    /// Features that follow the power rules (a duplicate scan waiting for a charger…) hear each change here, after the
    /// engine: why heavy work has to wait now, or nil.
    var powerChanged: [(String?) -> Void] = []

    init(settings: AppSettings) {
        let download = ModelDownload(folder: settings.modelsDirectory)
        let model = AppModel(settings: settings, download: download)
        var engineRef: Engine?
        weak var appRef: AppController?
        let power = PowerPolicy(indexOnBattery: settings.indexOnBattery) { blocker in
            engineRef?.setBackfillBlocker(blocker)
            appRef?.powerChanged.forEach { $0(blocker) }
        }
        log("power: \(PowerPolicy.onACPower() ? "AC" : "battery"), backfill \(power.blocker.map { "waits (\($0))" } ?? "may run")")
        let schedule = IndexSchedule(hours: settings.indexHoursOn ? settings.indexHours : nil) { until in
            engineRef?.setHeldUntil(until)
        }
        if let until = schedule.waitsUntil {
            log("schedule: indexing waits until \(until.formatted(date: .omitted, time: .shortened))")
        }
        let engine = Engine(settings: settings, backfillBlocker: power.blocker,
                            heldUntil: schedule.waitsUntil) { status in
            let before = model.statusLine
            model.status = status
            if model.statusLine != before { log("status: \(model.statusLine)") }
        }
        engineRef = engine
        Estimates.indexDirectory = settings.indexDirectory
        self.download = download
        self.model = model
        self.power = power
        self.schedule = schedule
        self.engine = engine
        updates = Updates(model: model)
        appRef = self
    }

    /// `showWindow`: opened by hand (not at login), so the search window comes up once the app is set up.
    func start(showWindow: Bool = false) {
        panel = SearchPanelController(app: self)
        searchWindow = SearchWindowController(app: self)
        settingsWindow = SettingsWindowController(app: self)
        statusMenu = StatusMenuController(model: model)
        statusMenu.onSearch = { [weak self] in self?.panel.show() }
        statusMenu.onOpenWindow = { [weak self] in self?.showSearchWindow() }
        statusMenu.onSettings = { [weak self] in self?.showSettings() }
        statusMenu.onChooseFolders = { [weak self] in self?.chooseFolders() }
        statusMenu.onPauseChanged = { [weak self] paused in self?.engine.setPaused(paused) }
        statusMenu.onCheckForUpdates = { [weak self] in self?.updates.checkNow() }
        updates.onSessionEnded = { [weak self] in self?.windowClosed() }
        updates.start()

        hotkeyActions[.search] = { [weak self] in
            guard let self else { return }
            if let hotkeyTester { hotkeyTester() } else { panel.toggle() }
        }
        if let combo = KeyCombo(model.settings.hotkey) {
            model.hotkey = register(.search, combo) == nil ? combo : nil
            log(model.hotkey == nil ? "hotkey \(combo.display) is taken by another app" : "hotkey \(combo.display)")
        } else {
            log("hotkey: can't read \"\(model.settings.hotkey)\" (try cmd+shift+space)")
        }
        startFeatures()

        Previews.shared.passage = { [engine] id, code in await engine.text(ofSegment: id, code: code) }
        CodeEditor.current = CodeEditor.chosen(model.settings.codeEditor)
        download.onReady = { [weak self] in self?.engine.modelArrived() }
        engine.start()
        let settings = model.settings
        if !settings.onboarded, settings.roots.isEmpty {
            showOnboarding()
        } else {
            // Set up already (the go-ahead came with onboarding), so a missing model just downloads.
            if !download.isReady { download.start() }
            if showWindow { showSearchWindow() }
        }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil,
                                                                               queue: .main) { [weak self] note in
                let volume = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                MainActor.assumeIsolated { self?.volumeChanged(volume) }
            })
        }
    }

    /// A drive was connected or ejected: only a chosen folder on it (or one that's missing) is of interest.
    private func volumeChanged(_ volume: String?) {
        guard let volume else { return }
        let prefix = volume.hasSuffix("/") ? volume : volume + "/"
        let affected = model.settings.roots.contains { $0.path == volume || $0.path.hasPrefix(prefix) }
            || !model.status.missingRoots.isEmpty
        guard affected else { return }
        log("volume: \(volume) came or went")
        engine.volumesChanged()
    }

    // MARK: Folders

    /// The folders to index from now on, and those to skip in them (and the file types, when given); the engine
    /// follows without a relaunch. A folder another chosen one already searches is dropped (its files would be found
    /// twice), and so is a skip with nothing around it to skip from (`FolderSelection`).
    func applyFolders(_ roots: [URL], excluded: [URL]? = nil, types: [String]? = nil) {
        let selection = FolderSelection(chosen: roots.map { AppSettings.folderURL($0.path).path },
                                        skipped: (excluded ?? model.settings.excludedFolders).map(\.path))
        let roots = selection.folders.map(AppSettings.folderURL)
        let excluded = selection.effectiveSkips.map(AppSettings.folderURL)
        let types = types ?? model.settings.excludedTypes
        if roots.count < selection.chosen.count {
            log("folders: \(selection.chosen.count - roots.count) inside another chosen folder, already covered")
        }
        let settings = model.settings
        guard roots != settings.roots || excluded != settings.excludedFolders || types != settings.excludedTypes
        else { return }
        AppSettings.save(roots: roots)
        AppSettings.save(excludedFolders: excluded)
        AppSettings.save(excludedTypes: types)
        model.settings.roots = roots
        model.settings.excludedFolders = excluded
        model.settings.excludedTypes = types
        engine.setFolders(roots: roots, excluded: excluded, excludedTypes: types)
    }

    func removeFolder(_ root: URL) {
        applyFolders(model.settings.roots.filter { $0.path != root.path })
    }

    func setExcluded(_ folders: [URL]) {
        AppSettings.save(excludedFolders: folders)
        model.settings.excludedFolders = folders
        engine.setFolders(roots: model.settings.roots, excluded: folders, excludedTypes: model.settings.excludedTypes)
    }

    /// File extensions never to index ("heic, .txt"); files of those types already indexed leave the index.
    func setExcludedTypes(_ text: String) {
        let types = IndexOptions.extensions(text).sorted()
        guard types != model.settings.excludedTypes else { return }
        AppSettings.save(excludedTypes: types)
        model.settings.excludedTypes = types
        engine.setFolders(roots: model.settings.roots, excluded: model.settings.excludedFolders, excludedTypes: types)
    }

    // MARK: Code search

    /// The code folders from now on (none turns code search off and deletes the code index), and those skipped in
    /// them, by `FolderSelection`'s rule.
    func applyCodeFolders(_ roots: [URL], excluded: [URL]) {
        let selection = FolderSelection(chosen: roots.map { AppSettings.folderURL($0.path).path },
                                        skipped: excluded.map(\.path))
        let roots = selection.folders.map(AppSettings.folderURL)
        let excluded = selection.effectiveSkips.map(AppSettings.folderURL)
        guard roots != model.settings.codeRoots || excluded != model.settings.codeExcluded else { return }
        AppSettings.save(codeRoots: roots, excluded: excluded)
        model.settings.codeRoots = roots
        model.settings.codeExcluded = excluded
        engine.setCodeFolders(roots: roots, excluded: excluded)
    }

    func removeCodeFolder(_ root: URL) {
        applyCodeFolders(model.settings.codeRoots.filter { $0.path != root.path },
                         excluded: model.settings.codeExcluded.filter { !FolderSelection.isInside($0.path, root.path) })
    }

    /// The editor code results open in (a bundle id; "" for each file's default app).
    func setCodeEditor(_ id: String) {
        AppSettings.save(codeEditor: id)
        model.settings.codeEditor = id
        CodeEditor.current = CodeEditor.chosen(id)
        log("code results open in \(CodeEditor.current.name)")
    }

    func setIndexOnBattery(_ on: Bool) {
        AppSettings.save(indexOnBattery: on)
        model.settings.indexOnBattery = on
        power.setIndexOnBattery(on)
    }

    /// "Index only at set hours": on or off, and the hours (kept while it's off).
    func setIndexHours(on: Bool, hours: IndexHours) {
        AppSettings.save(indexHoursOn: on, hours: hours)
        model.settings.indexHoursOn = on
        model.settings.indexHours = hours
        schedule.setHours(on ? hours : nil)
    }

    /// Asks for folders with the standard open panel (as a sheet when there's a window).
    func pickFolders(for window: NSWindow?, prompt: String = "Add", then done: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = prompt
        panel.message = "Choose folders for Nookshaw to search."
        let finish = { (response: NSApplication.ModalResponse) in
            done(response == .OK ? panel.urls.map { AppSettings.folderURL($0.path) } : [])
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// No folders yet: onboarding if it never ran, else Settings' folder list with Add Folders open.
    func chooseFolders() {
        guard model.settings.onboarded else { return showOnboarding() }
        showSettings(.folders)
        settingsWindow.addFolders()
    }

    /// Settings → Code with its folders' sheet open.
    func chooseCodeFolders() {
        showSettings(.code)
        settingsWindow.addCodeFolders()
    }

    // MARK: Hotkey

    /// Nil when `combo` is now the search hotkey, else why it can't be.
    func setHotkey(_ combo: KeyCombo) -> String? {
        if let conflict = combo.systemConflict { return conflict }
        if let problem = register(.search, combo) { return problem }
        AppSettings.save(hotkey: combo.spec)
        model.settings.hotkey = combo.spec
        model.hotkey = combo
        log("hotkey: \(combo.display)")
        return nil
    }

    /// The shortcut recorder is listening (the hotkeys step aside so pressing one reaches the recorder).
    func hotkeyRecording(_ on: Bool) {
        if on { hotkeys.suspend() } else { hotkeys.resume() }
    }

    /// A feature's hotkey at launch: its saved combination (`hotkey.<name>`), else `fallback`; "" leaves it off. Nil
    /// when it's off or can't be had (logged).
    @discardableResult
    func registerHotkey(_ name: HotkeyName, default fallback: String, action: @escaping () -> Void) -> KeyCombo? {
        hotkeyActions[name] = action
        let spec = AppSettings.hotkey(name) ?? fallback
        guard !spec.isEmpty else {
            log("hotkey \(name): off")
            return nil
        }
        guard let combo = KeyCombo(spec) else {
            log("hotkey \(name): can't read \"\(spec)\"")
            return nil
        }
        if let problem = register(name, combo) {
            log("hotkey \(name): \(problem)")
            return nil
        }
        log("hotkey \(name): \(combo.display)")
        return combo
    }

    /// A feature's new hotkey from its Settings recorder (nil turns it off), saved as `hotkey.<name>`. Nil when done,
    /// else why it can't be. The feature registers it with `registerHotkey` first, which gives it its action.
    func setHotkey(_ combo: KeyCombo?, for name: HotkeyName) -> String? {
        guard name != .search else { return combo.map(setHotkey) ?? "The search shortcut can't be turned off" }
        guard let combo else {
            hotkeys.unregister(name: name)
            AppSettings.save(hotkey: "", for: name)
            log("hotkey \(name): off")
            return nil
        }
        if let conflict = combo.systemConflict { return conflict }
        if let problem = register(name, combo) { return problem }
        AppSettings.save(hotkey: combo.spec, for: name)
        log("hotkey \(name): \(combo.display)")
        return nil
    }

    /// Nil when `name` now has `combo`, else why not, in the recorder's words.
    private func register(_ name: HotkeyName, _ combo: KeyCombo) -> String? {
        guard let action = hotkeyActions[name] else { return "Nothing to run for \(name)'s shortcut" }
        switch hotkeys.register(name: name, combo: combo, action: action) {
        case .success: return nil
        case .failure(.usedBy(let other)): return "Nookshaw's \(other) shortcut is \(combo.display)"
        case .failure(.taken): return "Another app is using \(combo.display)"
        }
    }

    // MARK: Features
    //
    // Each feature (clipboard, keyboard lock, shelf, …) is created and wired here, in one block of its own in
    // `startFeatures()` and one property below, so features merge one after another without touching each other's
    // lines. The block may register a hotkey (`registerHotkey`), add a menu section (`statusMenu.addSection`) and a
    // window check (`featureWindowsOpen`); everything else (settings, its Settings tab's view, debug hooks) lives in
    // the feature's own files.

    // Features' controllers, one line each.
    private(set) var keyboardLock: KeyboardLockController!
    private(set) var shelf: ShelfController!
    private(set) var meetings: MeetingsController!
    private(set) var clipboard: ClipboardController!
    private(set) var meetingPrep: MeetingPrepController!
    private(set) var ai: AIController!
    private(set) var terminal: TerminalController!
    private(set) var duplicates: DuplicatesController!

    /// Runs once at launch, after the menu and the search hotkey are set up and before the engine starts.
    private func startFeatures() {
        // One block per feature.

        // Keyboard cleaning lock
        keyboardLock = KeyboardLockController(app: self)
        registerHotkey(.keyboardLock, default: "") { [weak self] in self?.keyboardLock.startLock() }
        statusMenu.addSection("keyboardLock", order: 30) { [weak self] in self?.keyboardLock.menuItems() ?? [] }
        featureWindowsOpen.append { [weak self] in self?.keyboardLock.guideOpen == true }

        // Drop shelf
        shelf = ShelfController(app: self)
        registerHotkey(.dropShelf, default: ShelfSettings.defaultHotkey) { [weak self] in self?.shelf.toggle() }
        statusMenu.addSection("shelf", order: 20) { [weak self] in self?.shelf.menuItems() ?? [] }

        // Duplicate finder
        duplicates = DuplicatesController(app: self, blocker: power.blocker)
        statusMenu.addSection("duplicates", order: 50) { [weak self] in self?.duplicates.menuItems() ?? [] }
        featureWindowsOpen.append { [weak self] in self?.duplicates.isVisible == true }
        powerChanged.append { [weak self] blocker in self?.duplicates.powerChanged(blocker) }

        // Calendar meetings
        meetings = MeetingsController(app: self, settings: MeetingsSettings.load())
        statusMenu.addSection("meetings", order: 40) { [weak self] in self?.meetings.menuItems() ?? [] }
        featureWindowsOpen.append { [weak self] in self?.meetings.window.isVisible == true }
        meetings.start()

        // Meeting reminders and prep
        meetingPrep = MeetingPrepController(app: self, meetings: meetings)
        meetingPrep.start()

        // Clipboard history
        clipboard = ClipboardController(app: self, power: power)
        registerHotkey(.clipboard, default: "") { [weak self] in self?.clipboard.toggle() }
        statusMenu.addSection("clipboard", order: 10) { [weak self] in self?.clipboard.menuItems() ?? [] }
        featureWindowsOpen.append { [weak self] in self?.clipboard.isVisible == true }
        clipboard.start()

        // On-demand AI
        ai = AIController(app: self, power: power)
        statusMenu.addSection("ai", order: 60) { [weak self] in self?.ai.menuItems() ?? [] }

        // Terminal commands
        terminal = TerminalController(app: self, settings: TerminalSettings.load())
        terminal.start()
    }

    // MARK: Login item

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Dev builds (anywhere but /Applications) don't suggest it, so trying a build never adds a login item.
    var suggestsLaunchAtLogin: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    /// Nil when done, else why it failed.
    func setLaunchAtLogin(_ on: Bool) -> String? {
        guard on != launchesAtLogin else { return nil }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            log("login item: \(on ? "on" : "off")")
            return nil
        } catch {
            log("login item: \(error)")
            return error.localizedDescription
        }
    }

    // MARK: Windows

    func showSearchWindow(query: String? = nil, kind: ResultGroupKind? = nil) {
        searchWindow.show(query: query, kind: kind)
    }

    /// No tab: the one shown last (General the first time).
    func showSettings(_ tab: SettingsTab? = nil) {
        settingsWindow.show(tab)
    }

    func showOnboarding() {
        let onboarding = self.onboarding ?? OnboardingController(app: self)
        self.onboarding = onboarding
        onboarding.show()
    }

    /// Onboarding closed: by Done, or by its close button. Folders chosen by then count as set up.
    func onboardingClosed() {
        hotkeyTester = nil
        if model.hasFolders {
            AppSettings.saveOnboarded()
            model.settings.onboarded = true
        }
        onboarding = nil
        windowClosed()
    }

    /// Brings a window forward, with the Dock icon showing while any window is open. Offscreen test runs only build it.
    func present(_ window: NSWindow) {
        guard !Self.offscreen else { return }
        NSApp.setActivationPolicy(.regular)
        bringAppToFront()
        window.makeKeyAndOrderFront(nil)
    }

    /// A window closed: the Dock icon goes once none is left.
    func windowClosed() {
        DispatchQueue.main.async { [self] in
            let open = [searchWindow?.isVisible, settingsWindow?.isVisible, onboarding?.isVisible]
                .contains { $0 == true } || featureWindowsOpen.contains { $0() }
            if !open {
                NSApp.setActivationPolicy(.accessory)
                Thumbnails.shared.clear()
                Previews.shared.clear()
            }
        }
    }
}

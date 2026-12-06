import AppKit
import ApplicationServices
import NookshawKit
import Observation

extension HotkeyName {
    static let clipboard: HotkeyName = "clipboard"
}

/// `ClipStore` on a queue of its own (utility QoS), opened on first use: the main thread never waits on SQLite or on
/// an image folder being removed.
nonisolated final class ClipStoreQueue: @unchecked Sendable {
    let directory: URL
    private let queue = DispatchQueue(label: "Nookshaw.clipboard", qos: .utility)
    private var store: ClipStore?   // queue only
    private var failed = false      // queue only

    init(directory: URL) {
        self.directory = directory
    }

    /// Nil when the store can't open or `body` threw (both logged; never with clip contents).
    @discardableResult
    func run<T: Sendable>(_ body: @escaping @Sendable (ClipStore) throws -> T) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let store = open() else { return continuation.resume(returning: nil) }
                do {
                    continuation.resume(returning: try body(store))
                } catch {
                    log("clipboard: \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func open() -> ClipStore? {
        if let store { return store }
        guard !failed else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Only this user may look inside, as the shelf's store does.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            // Secrets that slip past the filters must not end up in Time Machine. (`.noindex` keeps Spotlight out.)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let store = try ClipStore(directory: directory, logger: { log($0) })
            log("clipboard: store in \(tildePath(store.directory.path)), \(try store.count()) items, excluded from backups")
            self.store = store
            return store
        } catch {
            failed = true
            log("clipboard: can't open the store: \(error)")
            return nil
        }
    }
}

/// Clipboard history in the app: recording (`ClipboardWatcher`), the store, the window and its actions, cleanup on a
/// schedule, and the batches of image text and meaning data (`ClipboardProcessor`). Logs never hold clip contents.
@Observable
final class ClipboardController {
    enum Hint: Equatable {
        /// Paste needs Accessibility: copied instead, and how to allow it.
        case pastePermission
        case note(String)
    }

    private(set) var settings: ClipboardSettings
    /// What the window lists: the newest first, or the search's results.
    private(set) var items: [ClipRecord] = []
    private(set) var isLoaded = false
    /// A search's results are still coming (meaning results join after the keyword ones).
    private(set) var isSearching = false
    var selection: Int64?
    private(set) var hint: Hint?
    var query = "" {
        didSet { if query != oldValue { reload() } }
    }

    /// More actions for an item's right-click menu, after the window's own: Add to Shelf, and Summarize while AI is
    /// on (both added in `start()`). Called each time the menu opens; return [] to skip.
    @ObservationIgnored static var extraActions: [(ClipRecord) -> [NSMenuItem]] = []

    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored let store: ClipStoreQueue
    @ObservationIgnored let watcher: ClipboardWatcher
    @ObservationIgnored private(set) lazy var processor = ClipboardProcessor(clipboard: self, power: power)
    @ObservationIgnored private(set) lazy var window = ClipboardWindowController(clipboard: self)
    @ObservationIgnored private let power: PowerPolicy
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var meaningTask: Task<Void, Never>?
    @ObservationIgnored private var cleanupTimer: Timer?
    @ObservationIgnored private var thumbnails: [Int64: NSImage] = [:]
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    /// Embeds texts (`document` for items, else a query); nil when there's no model. Debug runs swap in a fake.
    @ObservationIgnored var embed: (_ texts: [String], _ query: Bool) async -> [[Float]]?
    /// Debug runs: Paste never presses ⌘V, and Open Privacy Settings only logs.
    @ObservationIgnored var dryRun = AppController.offscreen

    /// Offscreen (test) runs watch a pasteboard of their own, so the real clipboard is never read or written.
    static let debugPasteboard = NSPasteboard.Name("com.spb722.Nookshaw.debug.clipboard")

    init(app: AppController, power: PowerPolicy, settings: ClipboardSettings = .load()) {
        self.app = app
        self.power = power
        self.settings = settings
        store = ClipStoreQueue(directory: settings.directory)
        let pasteboard = AppController.offscreen ? NSPasteboard(name: Self.debugPasteboard) : .general
        watcher = ClipboardWatcher(pasteboard: pasteboard, excluded: Set(settings.excludedApps))
        let engine = app.engine
        embed = { texts, query in
            if query { return await engine.embedForAsk(texts[0]).map { [$0.values] } }
            return await engine.embedDocuments(texts)
        }
        watcher.onCopy = { [weak self] copy in self?.record(copy) }
        log("clipboard: recording \(settings.enabled ? settings.paused ? "paused" : "on" : "off"), "
            + "keeping \(settings.retention.title), image text \(settings.ocr ? "on" : "off")"
            + (AppController.offscreen ? ", watching a private debug pasteboard" : ""))
    }

    /// From `AppController.startFeatures()`: start watching, and the cleanup schedule (launch +10 s, then hourly).
    func start() {
        watcher.setActive(isRecording)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.cleanup("launch") }
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanup("hourly") }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        cleanupTimer = timer
        processor.start()
        // Batches waiting on the power rules look again when those change, instead of on a timer.
        app.powerChanged.append { [weak self] _ in self?.processor.nudge() }
        // Add to Shelf, and AI's Summarize while AI is on, in an item's right-click menu.
        Self.extraActions.append { [weak self] clip in self?.shelfItems(clip) ?? [] }
        Self.extraActions.append { [weak self] clip in self?.summaryItems(clip) ?? [] }
    }

    var isRecording: Bool { settings.enabled && !settings.paused }
    var isPaused: Bool { settings.paused }
    var pasteboard: NSPasteboard { watcher.pasteboard }

    // MARK: Recording

    private func record(_ copy: ClipboardWatcher.Copy) {
        let (source, name, ocr) = (copy.sourceBundleID, copy.sourceName, settings.ocr)
        let from = name.map { " from \($0)" } ?? ""
        switch copy.content {
        case .image(let data, let type):
            // Decoding, the PNG and the thumbnail happen off the main thread; nothing is written for a picture over
            // the limits.
            Task.detached(priority: .utility) { [store] in
                switch ClipboardImages.prepare(data, type: type, limits: ClipLimits()) {
                case .ready(let image):
                    let saved = await store.run { try $0.insert(image: image, sourceBundleID: source, sourceName: name,
                                                                ocrEnabled: ocr) }
                    await self.recorded(saved ?? nil, kind: .image, from: from)
                case .tooLarge: log("clipboard: skipped (image size)")
                case .unreadable: log("clipboard: skipped (unreadable image)")
                }
            }
        case .text(let text):
            Task { recorded(await store.run { try $0.insert(text: text, sourceBundleID: source, sourceName: name) } ?? nil,
                            kind: .text, from: from) }
        case .link(let url):
            Task { recorded(await store.run { try $0.insert(url: url, sourceBundleID: source, sourceName: name) } ?? nil,
                            kind: .link, from: from) }
        case .files(let urls):
            Task { recorded(await store.run { try $0.insert(files: urls, sourceBundleID: source, sourceName: name) } ?? nil,
                            kind: .files, from: from) }
        }
    }

    private func recorded(_ clip: ClipRecord?, kind: ClipKind, from: String) {
        guard let clip else { return }
        log("clipboard: recorded \(kind.rawValue)\(from)\(clip.copyCount > 1 ? " (again, moved to the top)" : "")")
        // Nothing shows the list while the window is closed, and `show()` loads it afresh.
        if window.isShown { reload() }
        processor.nudge()
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != settings.enabled else { return }
        settings.enabled = on
        ClipboardSettings.save(enabled: on)
        log("clipboard: recording \(on ? "on" : "off")")
        watcher.setActive(isRecording)
    }

    func setPaused(_ paused: Bool) {
        guard paused != settings.paused else { return }
        settings.paused = paused
        ClipboardSettings.save(paused: paused)
        log("clipboard: recording \(paused ? "paused" : "resumed")")
        watcher.setActive(isRecording)
    }

    func togglePaused() {
        setPaused(!settings.paused)
    }

    /// A shorter period applies at once: what's now too old goes right away.
    func setRetention(_ retention: ClipRetention) {
        guard retention != settings.retention else { return }
        let days = { (value: ClipRetention) in value == .forever ? Int.max : value.rawValue }
        let shorter = days(retention) < days(settings.retention)
        settings.retention = retention
        ClipboardSettings.save(retention: retention)
        log("clipboard: keeping \(retention.title)")
        if shorter { cleanup("retention shortened") }
    }

    func setExcludedApps(_ ids: [String]) {
        let ids = Array(Set(ids)).sorted()
        guard ids != settings.excludedApps else { return }
        settings.excludedApps = ids
        ClipboardSettings.save(excludedApps: ids)
        watcher.excluded = Set(ids)
        log("clipboard: \(ids.count) excluded apps")
    }

    func setOCR(_ on: Bool) {
        guard on != settings.ocr else { return }
        settings.ocr = on
        ClipboardSettings.save(ocr: on)
        log("clipboard: image text \(on ? "on" : "off")")
    }

    // MARK: Cleanup

    func cleanup(_ reason: String) {
        let retention = settings.retention
        Task {
            guard let removed = await store.run({ try $0.cleanup(retention: retention) }) else { return }
            log("clipboard: cleanup (\(reason)) removed \(removed), keeping \(retention.title)")
            if removed > 0 { reload() }
        }
    }

    /// Clear History, after the confirmation.
    func clearHistory(includePinned: Bool) {
        Task {
            guard let removed = await store.run({ try $0.clearHistory(includePinned: includePinned) }) else { return }
            log("clipboard: cleared \(removed) items\(includePinned ? ", pinned too" : "")")
            thumbnails = [:]
            reload()
        }
    }

    /// Asks first: Clear History with an "also remove pinned items" choice. Nil when cancelled.
    func confirmClearHistory(in window: NSWindow? = nil) {
        Confirm.ask(Self.clearConfirmation(), in: window) { [weak self] answer in
            guard answer.confirmed else { return log("clipboard: clear cancelled") }
            self?.clearHistory(includePinned: answer.checked)
        }
    }

    /// Clear History is the default, as it was; the box starts unticked.
    static func clearConfirmation() -> ConfirmationSpec {
        ConfirmationSpec(kind: .destructive, title: "Clear clipboard history?",
                         body: "Every item and its saved pictures are deleted from this Mac. Files that items "
                            + "point to are not touched.",
                         checkbox: "Also remove pinned items", primary: "Clear History")
    }

    // MARK: The list and search

    /// The list again: the newest first, or the query's keyword results now and meaning results joining after.
    func reload() {
        generation += 1
        let current = generation
        meaningTask?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = true
        Task {
            let started = Date()
            let found = await store.run { store in
                text.isEmpty ? try store.list(limit: 200) : try store.keywordSearch(text, limit: 100)
            } ?? []
            guard current == generation else { return }
            show(found)
            guard !text.isEmpty else {
                isSearching = false
                return
            }
            log("clipboard search: \(found.count) by words in \(ms(since: started))")
            meaningTask = Task {
                await searchMeaning(text, keyword: found, generation: current)
                if current == generation { isSearching = false }
            }
        }
    }

    private func searchMeaning(_ text: String, keyword: [ClipRecord], generation current: Int) async {
        try? await Task.sleep(for: .milliseconds(150))   // typing on: only the last query is embedded
        guard !Task.isCancelled, current == generation, let count = await store.run({ try $0.vectorCount() }), count > 0,
              let vector = await embed([text], true)?.first else { return }
        let started = Date()
        guard let meaning = await store.run({ try $0.cosineSearch(vector: vector, limit: 50) }),
              !Task.isCancelled, current == generation else { return }
        let merged = ClipSearchMerge.merge(keyword: keyword, meaning: meaning)
        log("clipboard search: \(merged.count - keyword.count) more by meaning in \(ms(since: started))")
        show(merged)
    }

    private func show(_ found: [ClipRecord]) {
        items = found
        if selection.map({ id in !found.contains { $0.id == id } }) ?? true { selection = ordered.first?.id }
        isLoaded = true
    }

    /// Pinned first when nothing is typed (the window's sections), else the results' order.
    var ordered: [ClipRecord] {
        query.trimmingCharacters(in: .whitespaces).isEmpty ? pinned + recent : items
    }
    var pinned: [ClipRecord] { items.filter(\.pinned) }
    var recent: [ClipRecord] { items.filter { !$0.pinned } }
    var selected: ClipRecord? { items.first { $0.id == selection } }

    func moveSelection(_ step: Int) {
        let list = ordered
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection } ?? -1
        selection = list[max(0, min(list.count - 1, index + step))].id
    }

    func thumbnail(_ clip: ClipRecord) -> NSImage? {
        if let image = thumbnails[clip.id] { return image }
        guard let path = clip.thumbnailPath ?? clip.imagePath, let image = NSImage(contentsOfFile: path) else { return nil }
        thumbnails[clip.id] = image
        return image
    }

    func forgetThumbnails() {
        thumbnails = [:]
    }

    // MARK: Actions

    /// The files of a file item that are still there.
    static func existingFiles(_ clip: ClipRecord) -> [URL] {
        clip.files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func isMissing(_ clip: ClipRecord) -> Bool {
        clip.kind == .files && existingFiles(clip).isEmpty
    }

    /// Back on the clipboard with the kind of content it had, as the same item moving to the top.
    @discardableResult
    func copy(_ clip: ClipRecord) -> Bool {
        let board = pasteboard
        switch clip.kind {
        case .text:
            board.clearContents()
            board.setString(clip.text ?? "", forType: .string)
        case .link:
            guard let url = clip.url else { return false }
            board.clearContents()
            board.writeObjects([url as NSURL])
            board.setString(url.absoluteString, forType: .string)
        case .image:
            guard let path = clip.imagePath, let png = FileManager.default.contents(atPath: path) else {
                flash("The picture is gone")
                return false
            }
            board.clearContents()
            board.setData(png, forType: .png)
            if let tiff = NSImage(data: png)?.tiffRepresentation { board.setData(tiff, forType: .tiff) }
        case .files:
            let files = Self.existingFiles(clip)
            guard !files.isEmpty else {
                flash("The file is gone")
                return false
            }
            board.clearContents()
            board.writeObjects(files.map { $0 as NSURL })
        }
        watcher.ownWrite()
        let id = clip.id
        Task {
            await store.run { try $0.bump(id: id) }
            log("clipboard: copied an item back")
            reload()
        }
        return true
    }

    /// Copy, then ⌘V into the app that was in front (the window never activates Nookshaw, so it still is). Without
    /// Accessibility it stays copied, and the window says how to allow pasting.
    func paste(_ clip: ClipRecord) {
        guard copy(clip) else { return }
        guard AXIsProcessTrusted() else {
            log("clipboard: paste needs Accessibility; copied instead")
            hint = .pastePermission
            return
        }
        window.close()
        guard !dryRun else { return log("clipboard: paste (dry run: ⌘V not pressed)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)   // V
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
            log("clipboard: pasted")
        }
    }

    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        log("clipboard: opening \(url.absoluteString)\(dryRun ? " (dry run)" : "")")
        if !dryRun { NSWorkspace.shared.open(url) }
    }

    func setPinned(_ clip: ClipRecord, _ pinned: Bool) {
        let id = clip.id
        Task {
            await store.run { try $0.pin(id: id, pinned: pinned) }
            log("clipboard: \(pinned ? "pinned" : "unpinned") an item")
            reload()
        }
    }

    func delete(_ clip: ClipRecord) {
        let id = clip.id
        if selection == id {
            let list = ordered
            let index = list.firstIndex { $0.id == id } ?? 0
            selection = list.indices.contains(index + 1) ? list[index + 1].id : index > 0 ? list[index - 1].id : nil
        }
        thumbnails[id] = nil
        Task {
            await store.run { try $0.delete(id: id) }
            log("clipboard: deleted an item")
            reload()
        }
    }

    /// The text AI's Summarize works on: the item's text, else what was read in its picture (`ClipText.summaryText`),
    /// with a title such as "Clipboard item, 10:42". Nil for an item without text.
    func summaryText(of clip: ClipRecord) -> (text: String, title: String)? {
        ClipText.summaryText(clip).map { ($0, Self.summaryTitle(clip)) }
    }

    static func summaryTitle(_ clip: ClipRecord) -> String {
        "Clipboard item, \(clip.lastCopied.formatted(date: .omitted, time: .shortened))"
    }

    func flash(_ text: String) {
        hint = .note(text)
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled, hint == .note(text) else { return }
            hint = nil
        }
    }

    func dismissHint() {
        hint = nil
    }

    // MARK: The window

    var isVisible: Bool { window.isVisible }

    func show() {
        window.show()
        reload()
        processor.windowOpened()
    }

    func close() {
        window.close()
    }

    func toggle() {
        isVisible ? close() : show()
    }

    func search(_ text: String) {
        query = text
    }

    func snapshot(to url: URL) throws {
        try window.snapshot(to: url)
    }
}


import AppKit
import NookshawKit
import Observation
import Quartz
import SwiftUI

/// The duplicate finder in the app: the Duplicates window, its scan and the Move to Trash that follows.
///
/// A scan runs only when Scan is pressed, on a serial queue of its own (search keeps `searchQueue`), with its own
/// read-only look at the index (`DuplicateScanner`). It follows the power rules as the backfill does: while
/// `PowerPolicy` says heavy work has to wait, hashing waits, and `powerChanged` wakes it when that changes (nothing
/// polls). Results are a snapshot: nothing is kept after the window closes, and the Trash re-checks every file first.
@Observable
final class DuplicatesController {
    enum Phase: Equatable {
        case idle, scanning, finished, cancelled
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var progress: DuplicateProgress?
    /// Files read so far in this scan (the scanner counts each same-size bucket on its own).
    private(set) var filesRead = 0
    private(set) var report: DuplicateReport?
    /// Files ticked for the Trash.
    var selected: Set<Int64> = []
    /// The row Space previews and the arrows move.
    var focused: Int64?
    /// The folder to scan: nil for every chosen folder.
    var folder: String?
    var kinds = DuplicatesController.allKinds
    var threshold: Float {
        didSet { if threshold != oldValue { DuplicateSettings.save(threshold: threshold) } }
    }
    private(set) var preferredFolders: [URL]
    private(set) var moving = false
    /// What the last Move to Trash did.
    private(set) var trashResult: DuplicateTrashResult?
    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored private let blocker: DuplicateBlocker
    @ObservationIgnored private let queue = DispatchQueue(label: "Nookshaw.duplicates", qos: .utility)
    @ObservationIgnored private var control: DuplicateScanControl?
    /// Which scan is current: a cancelled one's late progress is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var window: QuickLookWindow?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private let delegate = WindowDelegate()
    /// Debug runs: the report a scan would have given, shown without scanning (`-debugDuplicates`).
    @ObservationIgnored var debugReport: DuplicateReport?
    /// Debug runs: scan this index (the `-debugDuplicates` fixture's) instead of the app's.
    @ObservationIgnored var debugIndex: URL?

    /// Code lives in its own index, so it's never among the kinds.
    static let allKinds = Set(FileKind.allCases).subtracting([.code])

    init(app: AppController, blocker: String?, settings: DuplicateSettings = .load()) {
        self.app = app
        self.blocker = DuplicateBlocker(blocker)
        threshold = settings.threshold
        preferredFolders = settings.preferredFolders
        ResultMenu.extraActions.append { [weak self] url in self?.resultItems(url) ?? [] }
    }

    var isVisible: Bool { window?.isVisible == true }
    var isScanning: Bool { phase == .scanning }

    // MARK: Menus

    /// The menu-bar menu's item, right under Open Nookshaw.
    func menuItems() -> [NSMenuItem] {
        [ActionMenuItem("Find Duplicates…") { [weak self] in self?.show() }]
    }

    /// A result's right-click item: duplicates in the folder it's in.
    func resultItems(_ url: URL) -> [NSMenuItem] {
        let folder = url.deletingLastPathComponent().path
        guard app.model.settings.roots.contains(where: { FolderSelection.isInside(folder, $0.path) }) else { return [] }
        return [ActionMenuItem("Find Duplicates in This Folder…") { [weak self] in
            guard let self else { return }
            if !isScanning { self.folder = folder }
            show()
        }]
    }

    // MARK: Scope and settings

    /// The chosen folders that are connected now; a scan never reads an unplugged drive's rows.
    var connectedRoots: [URL] {
        let missing = Set(app.model.status.missingRoots)
        return app.model.settings.roots.filter { !missing.contains($0.path) }
    }

    /// What a scan covers: the narrowed folder, else every connected chosen folder.
    var scopeFolders: [String] {
        if let folder { return [folder] }
        return connectedRoots.map(\.path)
    }

    var scopeTitle: String {
        folder.map { tildePath($0) } ?? (connectedRoots.count == 1 ? tildePath(connectedRoots[0].path) : "your folders")
    }

    func setPreferredFolders(_ folders: [URL]) {
        var seen = Set<String>()
        preferredFolders = folders.filter { seen.insert($0.path).inserted }
        DuplicateSettings.save(preferredFolders: preferredFolders)
        log("duplicates: prefer keeping files in \(preferredFolders.map { tildePath($0.path) })")
    }

    // MARK: Scanning

    func scan() {
        guard !isScanning else { return }
        let folders = scopeFolders
        guard !folders.isEmpty else {
            phase = .failed("No folders to scan. Choose folders for Nookshaw in Settings first.")
            return
        }
        guard !kinds.isEmpty else {
            phase = .failed("Choose at least one kind of file to look at.")
            return
        }
        if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        (report, selected, focused, trashResult, progress, filesRead) = (nil, [], nil, nil, nil, 0)
        phase = .scanning
        generation += 1
        started = Date()
        let current = generation
        let scope = DuplicateScope(folders: folders, skippedFolders: app.model.settings.excludedFolders.map(\.path),
                                   kinds: kinds)
        let (threshold, preferred) = (threshold, preferredFolders.map(\.path))
        log("duplicates: scan of \(folders.map(tildePath).joined(separator: ", ")), "
            + "\(kinds.count == Self.allKinds.count ? "all kinds" : kinds.map(\.rawValue).sorted().joined(separator: ","))"
            + ", look-alikes at \(String(format: "%.2f", threshold))"
            + (blocker.value.map { " (waits: \($0))" } ?? ""))
        if let debugReport {
            return finished(.success(debugReport), current)
        }
        let control = DuplicateScanControl()
        self.control = control
        let (directory, blocker) = (debugIndex ?? app.model.settings.indexDirectory, blocker)
        queue.async { [weak self] in
            let result = Result { () throws -> DuplicateReport in
                // Never make an index just to scan it: no index yet means nothing to compare.
                guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(IndexStore.mainFile).path)
                else { throw DuplicateFailure.noIndex }
                let store = try IndexStore(directory: directory)
                // Progress comes per file; the window needs it ten times a second at most.
                var lastSent = Date.distantPast, lastPhase: DuplicateProgress.Phase?
                return try DuplicateScanner(store: store).scan(
                    scope: scope, threshold: threshold, preferredFolders: preferred, control: control,
                    shouldPause: { blocker.value },
                    progress: { progress in
                        let now = Date()
                        guard progress.phase != lastPhase || now.timeIntervalSince(lastSent) > 0.1
                            || progress.phase == .quickHash || progress.phase == .fullHash else { return }
                        (lastSent, lastPhase) = (now, progress.phase)
                        Task { @MainActor in self?.progressed(progress, current) }
                    })
            }
            Task { @MainActor in self?.finished(result, current) }
        }
    }

    func cancel() {
        guard isScanning else { return }
        log("duplicates: cancel")
        control?.cancel()
    }

    /// The power rules changed (`AppController.powerChanged`): a waiting scan looks again.
    func powerChanged(_ reason: String?) {
        blocker.value = reason
        guard isScanning else { return }
        log("duplicates: power \(reason.map { "says wait (\($0))" } ?? "allows hashing"), waking the scan")
        control?.wake()
    }

    private func progressed(_ new: DuplicateProgress, _ current: Int) {
        guard current == generation, isScanning else { return }
        if new.phase == .waiting, progress?.phase != .waiting {
            log("duplicates: paused: \(new.waitingReason ?? "?")")
        } else if new.phase != .waiting, progress?.phase == .waiting {
            log("duplicates: resumed (\(new.phase.rawValue))")
        }
        if (new.phase == .quickHash || new.phase == .fullHash), new.completed > 0 { filesRead += 1 }
        progress = new
    }

    private func finished(_ result: Result<DuplicateReport, Error>, _ current: Int) {
        guard current == generation else { return }
        control = nil
        let seconds = String(format: "%.1f s", Date().timeIntervalSince(started))
        switch result {
        case .success(let report) where report.cancelled:
            // A cancelled scan offers nothing for removal.
            self.report = nil
            phase = .cancelled
            log("duplicates: cancelled after \(seconds)")
        case .success(let report):
            self.report = report
            selected = report.defaultSelectedIDs
            focused = report.groups.first?.members.first?.id
            phase = .finished
            let exact = report.groups.filter { $0.kind == .exact }.count
            let skipped = report.skipped
            let found = "\(exact) exact and \(report.groups.count - exact) look-alike groups in \(seconds), "
                + "\(report.candidateCount) files, \(bytes(report.suggestedBytesToFree)) suggested"
            let leftOut = "\(skipped.stale) changed, \(skipped.cloudOnly) in the cloud, \(skipped.hardLinks) hard links, "
                + "\(skipped.unreadable) unreadable, \(skipped.withoutVector) without a vector, "
                + "\(skipped.multipleVectors) with several"
            let capped = report.comparisonsTruncated ? ", comparisons capped" : ""
            log("duplicates: \(found); left out: \(leftOut); buffers \(bytes(Int64(report.peakBufferBytes)))\(capped)")
        case .failure(let error):
            phase = .failed(error is DuplicateFailure ? "Nookshaw has no index yet: add folders and let them index first."
                            : "The scan stopped: \(error.localizedDescription)")
            log("duplicates: scan failed: \(error)")
        }
    }

    // MARK: Selection

    /// Every file in the results by id (a file can sit in an exact group and in a look-alike group).
    private var members: [Int64: DuplicateMember] {
        (report?.groups ?? []).reduce(into: [:]) { all, group in
            for member in group.members { all[member.id] = member }
        }
    }

    var selectedBytes: Int64 {
        members.values.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    /// Groups with every copy ticked: one has to stay, so Move to Trash waits until one is unticked.
    var groupsWithNothingKept: [DuplicateGroup] {
        (report?.groups ?? []).filter { group in group.members.allSatisfy { selected.contains($0.id) } }
    }

    var canMoveToTrash: Bool {
        phase == .finished && !moving && !selected.isEmpty && groupsWithNothingKept.isEmpty
    }

    func toggle(_ id: Int64) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    var focusedMember: DuplicateMember? { focused.flatMap { members[$0] } }

    /// Every row in the order shown (↑ ↓ move through it).
    private var rowIDs: [Int64] { (report?.groups ?? []).flatMap { $0.members.map(\.id) } }

    func moveFocus(by offset: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        let index = focused.flatMap { ids.firstIndex(of: $0) } ?? -offset
        focused = ids[min(max(index + offset, 0), ids.count - 1)]
    }

    // MARK: Move to Trash

    /// "Move 3 files (2.1 MB) to the Trash?", with Cancel as the safe default.
    static func trashConfirmation(count: Int, bytes size: Int64) -> ConfirmationSpec {
        ConfirmationSpec(kind: .destructive,
                         title: "Move \(count) \(count == 1 ? "file" : "files") (\(bytes(size))) to the Trash?",
                         body: "Nookshaw checks each file first and skips any that changed since the scan. "
                            + "You can put them back from the Trash.",
                         primary: "Move to Trash", defaultChoice: .secondary)
    }

    /// Move to Trash pressed: confirm, then move.
    func confirmMoveToTrash() {
        guard canMoveToTrash, let window else { return }
        let confirmation = Self.trashConfirmation(count: selected.count, bytes: selectedBytes)
        log("duplicates: confirm moving \(selected.count) files (\(bytes(selectedBytes)))")
        Confirm.ask(confirmation, in: window) { [weak self] answer in
            guard answer.confirmed else { return log("duplicates: not moved (cancelled)") }
            self?.moveToTrash()
        }
    }

    /// The confirmed move: each file is re-checked (`DuplicateTrash`), then moved to the Trash, never deleted.
    func moveToTrash() {
        guard canMoveToTrash, let report else { return }
        moving = true
        trashResult = nil
        let ids = selected
        queue.async { [weak self] in
            let result = DuplicateTrash().move(report: report, selectedIDs: ids)
            Task { @MainActor in self?.moved(result) }
        }
    }

    private func moved(_ result: DuplicateTrashResult) {
        moving = false
        trashResult = result
        log("duplicates: moved \(result.moved.count) files (\(bytes(result.bytesFreed))) to the Trash, "
            + "skipped \(result.skipped.count)")
        for skip in result.skipped { log("duplicates: kept \(tildePath(skip.member.path)): \(skip.reason)") }
        guard var report = self.report else { return }
        // What's gone leaves its group; a group with one file left isn't a group any more.
        let gone = Set(result.moved.map(\.member.id))
        let preferred = preferredFolders.map(\.path)
        report.groups = report.groups.compactMap { group in
            let left = group.members.filter { !gone.contains($0.id) }
            guard left.count > 1 else { return nil }
            return left.count == group.members.count ? group
                : DuplicateGroup(kind: group.kind, members: left, preferredFolders: preferred)
        }
        self.report = report
        selected.subtract(gone)
        let remaining = Set(rowIDs)
        selected.formIntersection(remaining)
        if let focused, !remaining.contains(focused) { self.focused = rowIDs.first }
    }

    // MARK: Window

    func show() {
        let window = self.window ?? makeWindow()
        app.present(window)
        installKeyMonitor()
    }

    func close() {
        window?.close()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    private func makeWindow() -> QuickLookWindow {
        let window = QuickLookWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
        window.title = "Find Duplicates"
        window.applyNookTitledChrome()
        window.minSize = NSSize(width: 640, height: 440)
        window.isReleasedWhenClosed = false
        delegate.closing = { [weak self] in self?.windowClosing() }
        window.delegate = delegate
        window.contentView = NSHostingView(rootView: DuplicatesView(duplicates: self))
        window.center()
        self.window = window
        return window
    }

    /// Closing stops a scan and lets the results go: they were a snapshot of that moment.
    private func windowClosing() {
        cancel()
        generation += 1
        if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        (report, selected, focused, trashResult, progress, moving) = (nil, [], nil, nil, nil, false)
        if isScanning || phase == .finished { phase = .idle }
        window?.contentView = nil
        window = nil
        app.windowClosed()
    }

    /// Space previews the focused file, ↑ ↓ move, ⌘↩ shows it in Finder, Esc closes the preview.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window, event.window === window || QLPreviewPanel.sharedPreviewPanelExists()
                    && event.window === QLPreviewPanel.shared(),
                  !(window.firstResponder is NSTextView) else { return event }
            return handle(event) ? nil : event
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        switch event.keyCode {
        case 125, 126:   // ↓ ↑
            guard modifiers.isEmpty else { return false }
            moveFocus(by: event.keyCode == 125 ? 1 : -1)
            if previewing { updateQuickLook() }
        case 49 where modifiers.isEmpty && focused != nil:   // Space
            toggleQuickLook()
        case 36 where modifiers == .command:   // ⌘↩
            guard let member = focusedMember else { return false }
            showInFinder(member)
        case 53 where previewing:   // Esc
            QLPreviewPanel.shared().orderOut(nil)
        default:
            return false
        }
        return true
    }

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible {
            panel.orderOut(nil)
        } else if focusedMember != nil {
            updateQuickLook()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func quickLook(_ member: DuplicateMember) {
        focused = member.id
        let panel = QLPreviewPanel.shared()!
        updateQuickLook()
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }

    private func updateQuickLook() {
        window?.previewURL = focusedMember.map { URL(fileURLWithPath: $0.path) }
        QLPreviewPanel.shared().reloadData()
        if let member = focusedMember { log("duplicates: quick look \(URL(fileURLWithPath: member.path).lastPathComponent)") }
    }

    func showInFinder(_ member: DuplicateMember) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: member.path)])
    }

    func open(_ member: DuplicateMember) {
        NSWorkspace.shared.open(URL(fileURLWithPath: member.path))
    }

    /// The Duplicates window's delegate: only its close matters.
    private final class WindowDelegate: NSObject, NSWindowDelegate {
        var closing: () -> Void = {}

        func windowWillClose(_ notification: Notification) { closing() }
    }
}

/// Why hashing has to wait now, from the main thread's power changes to the scan's queue.
nonisolated final class DuplicateBlocker: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?

    init(_ reason: String?) {
        self.reason = reason
    }

    var value: String? {
        get { lock.withLock { reason } }
        set { lock.withLock { reason = newValue } }
    }
}

nonisolated enum DuplicateFailure: Error {
    case noIndex
}

import AppKit
import NookshawKit
import Observation
import Quartz
import SwiftUI

/// The search window, for the searches the panel is too small for: a big field, kind filters with counts, the results
/// as a grid of pictures, and the selected one in a preview pane with why it matched. The Dock icon shows while it's
/// open, and closing it frees its views (the app goes back to its idle size).
final class SearchWindowController: NSObject, NSWindowDelegate {
    let search: SearchModel
    private unowned let app: AppController
    private var window: QuickLookWindow?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?

    init(app: AppController) {
        self.app = app
        search = SearchModel(engine: app.engine, roots: { [model = app.model] in model.settings.roots.map(\.path) })
        // The category pills, while AI is on (the AI controller is made after this window's controller).
        search.tagged = { [unowned app] in
            guard let ai = app.ai, ai.isOn else { return nil }
            return ai.store.taggedPaths()
        }
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(query: String? = nil, kind: ResultGroupKind? = nil) {
        let window = self.window ?? makeWindow()
        if let query {
            search.filter = kind
            search.startOver(query: query)   // a new search: no Folder or Date left from the last one
        } else {
            search.refreshCategories()
        }
        app.present(window)
        if !AppController.offscreen { window.makeFirstResponder(search.field) }
        installKeyMonitor()
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> QuickLookWindow {
        let window = QuickLookWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        // An empty unified toolbar makes the title bar tall enough for the search field to sit beside the window
        // buttons.
        window.toolbar = NSToolbar(identifier: "NookshawSearch")
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Nookshaw"
        window.minSize = NSSize(width: 820, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // The frame is remembered in the app's real defaults, so dev runs (their own -defaultsSuite) don't keep it.
        if UserDefaults.standard.string(forKey: "defaultsSuite") == nil {
            window.setFrameAutosaveName("NookshawSearchWindow")
        }
        window.backgroundColor = Theme.NS.ground
        window.contentView = NSHostingView(rootView: SearchWindowView(search: search, model: app.model, app: app))
        if window.frame.origin == .zero { window.center() }
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        removeKeyMonitor()
        PreviewPlayback.shared.stop()
        window?.contentView = nil
        window = nil
        app.windowClosed()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window else { return event }
            // Keys typed here, or in Quick Look while this window is the one showing it (not the panel's).
            let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
                && event.window === QLPreviewPanel.shared() && QLPreviewPanel.shared().dataSource === window
            guard event.window === window || previewing else { return event }
            return handle(event) ? nil : event
        }
        // A click back in the search field: Space and ← → type again (after a click on a result, they were its).
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window, event.window === window, let field = search.field else { return event }
            if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { search.editing() }
            return event
        }
    }

    private func removeKeyMonitor() {
        for monitor in [keyMonitor, mouseMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        mouseMonitor = nil
    }

    /// Arrows move through the grid (← → only once you've arrowed, so they still move the cursor while you type),
    /// ↩ opens, ⌘↩ reveals, Space previews, ⌘C copies, Esc closes the preview or clears the search.
    private func handle(_ event: NSEvent) -> Bool {
        // An input method is composing (Japanese, Chinese…): ↩, the arrows and Esc are its keys until it's done.
        if (search.field?.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        switch event.keyCode {
        case 125, 126:   // ↓ ↑
            guard modifiers.isEmpty else { return false }
            search.move(by: event.keyCode == 125 ? search.columns : -search.columns)
        case 123, 124:   // ← →
            guard modifiers.isEmpty, search.navigated || previewing else { return false }
            search.move(by: event.keyCode == 124 ? 1 : -1)
        case 36, 76:   // ↩
            guard let row = search.selectedRow else { return false }
            if modifiers == .command {
                NSWorkspace.shared.activateFileViewerSelecting([row.url])
            } else if modifiers.isEmpty {
                search.open(row)
            } else {
                return false
            }
        case 49 where modifiers.isEmpty && (search.navigated || previewing) && search.selectedRow != nil:   // Space
            toggleQuickLook()
        case 16 where modifiers == .command:   // ⌘Y
            toggleQuickLook()
        case 18...23 where modifiers == .command:   // ⌘1 all, ⌘2…⌘6 one kind
            let kinds: [ResultGroupKind?] = [nil] + ResultGroupKind.files
            let index = [18, 19, 20, 21, 23, 22].firstIndex(of: Int(event.keyCode)) ?? 0   // key codes of 1…6
            search.filter = kinds[index]
        case 26 where modifiers == .command && app.model.hasCode:   // ⌘7: code
            search.filter = .code
        case 8 where modifiers == .command && search.navigated:   // ⌘C
            guard let row = search.selectedRow else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([row.url as NSURL])
        case 53:   // Esc
            if previewing {
                QLPreviewPanel.shared().orderOut(nil)
            } else if !search.query.isEmpty || search.hasFilters {
                search.startOver()
            } else {
                return false
            }
        default:
            return false
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
        return true
    }

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if search.selectedRow != nil {
            updateQuickLook()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Quick Look shows the selected result at its page or moment.
    private func updateQuickLook() {
        window?.previewURL = search.selectedRow?.url
        QLPreviewPanel.shared().reloadData()
        QuickLookMoment.show(search.selectedRow, in: QLPreviewPanel.shared())
    }
}

/// A window that hands Quick Look the selected file (Space / ⌘Y).
final class QuickLookWindow: NSWindow, QLPreviewPanelDataSource {
    var previewURL: URL?

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = self }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}

/// The window's query: keyword and meaning results together after a short pause in typing, optionally of one kind,
/// narrowed by Folder and Date (before ranking, `SearchScope`), in the chosen Sort, and grouped by folder when that's
/// on. A category is the query's `tag:` token, so the field, the pills and Settings always agree.
@Observable
final class SearchModel {
    var query = "" {
        didSet { if query != oldValue { run() } }
    }
    var filter: ResultGroupKind? {
        didSet { if filter != oldValue { run() } }
    }
    /// The Folder filter: a searched folder or one inside it (nil: all of them).
    var folder: String? {
        didSet { if folder != oldValue { run() } }
    }
    /// The Date filter, by each file's modified date (nil: any time).
    var dateBucket: DateBucket? {
        didSet { if dateBucket != oldValue { run() } }
    }
    /// The Sort chosen (nil: Relevance for words, Newest for a category alone).
    var sortChoice: ResultSort? {
        didSet { if sortChoice != oldValue { arrange() } }
    }
    /// Group by folder, remembered apart for category views (on at first) and other searches (off at first).
    var groupCategory = AppSettings.defaults.object(forKey: "searchWindow.groupCategory") as? Bool ?? true {
        didSet { AppSettings.defaults.set(groupCategory, forKey: "searchWindow.groupCategory"); arrange() }
    }
    var groupSearch = AppSettings.defaults.object(forKey: "searchWindow.groupSearch") as? Bool ?? false {
        didSet { AppSettings.defaults.set(groupSearch, forKey: "searchWindow.groupSearch"); arrange() }
    }
    private(set) var results = ResultSet.empty
    /// Results per kind for the query, whatever the filter (the counts on the kind buttons).
    private(set) var counts: [ResultGroupKind: Int] = [:]
    /// The categories that have files (Settings' order), and how many each has with the current Folder, Date and kind.
    private(set) var categories: [String] = []
    private(set) var categoryCounts: [String: Int] = [:]
    /// The strong results as shown: sorted, and in folder groups when grouping is on (`groups` empty when it's off).
    private(set) var strongShown: [ResultRow] = []
    private(set) var groups: [ShownGroup] = []
    private(set) var weakerShown: [ResultRow] = []
    /// The Folder menu: the searched folders and the folders holding results, with how many each holds.
    private(set) var folderChoices: [FolderChoice] = []
    private(set) var hasResults = false
    /// What the window shows instead of results: "code:" alone (what to type), or code search that's off.
    private(set) var codePhase: SearchPhase?
    var selection: String?
    var showWeaker = false
    var showsPreview = true
    /// You moved the selection with the arrow keys since the last edit: Space and ← → act on results then.
    private(set) var navigated = false
    /// The grid's columns right now (↑ ↓ move by a row).
    var columns = 4
    @ObservationIgnored weak var field: NSTextField?
    @ObservationIgnored private let engine: Engine
    /// The folders searched, for the results' breadcrumbs.
    @ObservationIgnored private let roots: () -> [String]
    /// Each category and its tagged paths while AI is on (nil: off, so no category pills).
    @ObservationIgnored var tagged: () -> [(name: String, paths: Set<String>)]? = { nil }
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var categoryTask: Task<Void, Never>?

    /// One folder's results when grouped.
    struct ShownGroup: Identifiable, Equatable {
        let folder: String
        let title: String
        let rows: [ResultRow]
        var id: String { folder }
    }

    /// A Folder menu item: `depth` 0 for a searched folder, 1 for a folder inside it.
    struct FolderChoice: Identifiable, Equatable {
        let path: String
        let title: String
        let count: Int
        let depth: Int
        var id: String { path }
    }

    init(engine: Engine, roots: @escaping () -> [String]) {
        self.engine = engine
        self.roots = roots
    }

    /// Every result shown, in the order shown (strong ones, then the weaker ones once they're unfolded).
    var rows: [ResultRow] { strongShown + (showWeaker ? weakerShown : []) }

    /// A search of code: the Code filter, or "code:" typed.
    var isCode: Bool { filter == .code || CodeQuery.text(of: query) != nil }
    var selectedRow: ResultRow? { rows.first { $0.id == selection } ?? rows.first }

    /// The query's `tag:` tokens, while AI is on (off, they're ordinary words).
    var selectedTags: [String] { TagFilter.lookup == nil ? [] : TagQuery.split(query).tags }
    /// A category alone, no words: listed whole, newest first, grouped by folder at first.
    var isCategoryView: Bool {
        !selectedTags.isEmpty && TagQuery.split(query).text.trimmingCharacters(in: .whitespaces).isEmpty
    }
    var effectiveSort: ResultSort { isCode ? .relevance : sortChoice ?? (isCategoryView ? .newest : .relevance) }
    var grouped: Bool {
        get { !isCode && (isCategoryView ? groupCategory : groupSearch) }
        set { if isCategoryView { groupCategory = newValue } else { groupSearch = newValue } }
    }
    /// Folder or Date set, or a category picked: what "Clear filters" resets.
    var hasFilters: Bool { folder != nil || dateBucket != nil || !selectedTags.isEmpty }

    func isSelected(category: String) -> Bool { selectedTags.contains { TagQuery.matches($0, category) } }

    /// A category pill: picks it (in place of any other, keeping the words), or clears it when it's the one picked.
    func toggle(category: String) {
        var rest = query
        for tag in selectedTags { rest = TagQuery.removing(tag, from: rest) }
        query = isSelected(category: category) ? rest : TagQuery.adding(category, to: rest)
    }

    /// "Clear filters": no category, Folder or Date; the words stay.
    func clearFilters() {
        folder = nil
        dateBucket = nil
        if !selectedTags.isEmpty { toggle(category: selectedTags[0]) }
    }

    /// The field's clear button, Esc, New Search and a new query from elsewhere: a fresh search keeps only Sort and
    /// grouping.
    func startOver(query: String = "") {
        folder = nil
        dateBucket = nil
        self.query = query
    }

    /// A click on a result: like the arrow keys, it makes Space and ← → act on the results.
    func select(_ row: ResultRow) {
        selection = row.id
        navigated = true
    }

    /// A click in the search field: keys are the text's again.
    func editing() {
        navigated = false
    }

    /// Puts the cursor in the search field (a click on the empty window lands there).
    func focusField() {
        guard let field, field.currentEditor() == nil else { return }
        field.window?.makeFirstResponder(field)
    }

    /// The file in its app, at the page or moment that matched when the app can be told where.
    func open(_ row: ResultRow) {
        engine.open(row)
    }

    /// ← → (±1) go through the results in the order shown. ↑ ↓ (±columns) go a row up or down in the grid; at a
    /// folder group's edge they go on into the next or previous group, to the same column where it has one.
    func move(by step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        defer { navigated = true }
        let index = selection.flatMap { ids.firstIndex(of: $0) } ?? -1
        guard abs(step) > 1, index >= 0 else {
            selection = ids[max(0, min(ids.count - 1, index + (index < 0 ? 1 : step)))]
            return
        }
        // The grid's sections: each group (or all strong results), then the weaker ones when shown.
        var sections = groups.isEmpty ? [strongShown] : groups.map(\.rows)
        if showWeaker, !weakerShown.isEmpty { sections.append(weakerShown) }
        var flat = 0
        guard let section = sections.firstIndex(where: { flat += $0.count; return index < flat }) else { return }
        let start = flat - sections[section].count, inSection = index - start
        let column = inSection % max(1, columns)
        if step > 0 {
            if inSection + step < sections[section].count {
                selection = ids[index + step]
            } else if inSection / max(1, columns) < (sections[section].count - 1) / max(1, columns) {
                selection = ids[start + sections[section].count - 1]   // the last row is shorter
            } else if section + 1 < sections.count {
                selection = ids[flat + min(column, sections[section + 1].count - 1)]
            }
        } else if inSection + step >= 0 {
            selection = ids[index + step]
        } else if section > 0 {
            let previous = sections[section - 1], previousStart = start - previous.count
            let lastRow = (previous.count - 1) / max(1, columns) * max(1, columns)
            selection = ids[previousStart + min(lastRow + column, previous.count - 1)]
        }
    }

    /// The Folder and Date filters as the search's scope (nil: neither is set).
    private var scope: SearchScope? {
        guard folder != nil || dateBucket != nil else { return nil }
        return SearchScope(pathPrefixes: folder.map { [$0] },
                           modified: dateBucket?.range(now: Date(), calendar: .autoupdatingCurrent))
    }

    /// The category pills: which categories have files at all, and how many each has with Folder, Date and kind.
    func refreshCategories() {
        categoryTask?.cancel()
        guard let tagged = tagged() else {
            categories = []
            categoryCounts = [:]
            return
        }
        let names = tagged.map(\.name)
        let paths = Dictionary(tagged.map { ($0.name, $0.paths) }, uniquingKeysWith: { first, _ in first })
        let scope = self.scope, kinds = isCode ? nil : filter?.kinds
        categoryTask = Task {
            let all = await engine.categoryCounts(paths)
            let narrowed = scope == nil && kinds == nil ? all : await engine.categoryCounts(paths, scope: scope, kinds: kinds)
            guard !Task.isCancelled else { return }
            categories = names.filter { (all[$0] ?? 0) > 0 || isSelected(category: $0) }
            categoryCounts = narrowed
        }
    }

    /// The results in the order and groups shown, and the Folder menu's choices.
    private func arrange() {
        let sort = effectiveSort
        func ordered(_ rows: [ResultRow]) -> [ResultRow] {
            let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return ResultOrdering.sort(Self.items(rows), by: sort).compactMap { byID[$0.path] }
        }
        let strong = ordered(results.ranked)
        if grouped {
            let byID = Dictionary(strong.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            groups = ResultOrdering.folderGroups(Self.items(strong), roots: roots()).map {
                ShownGroup(folder: $0.folder, title: $0.title, rows: $0.items.compactMap { byID[$0.path] })
            }
            strongShown = groups.flatMap(\.rows)
        } else {
            groups = []
            strongShown = strong
        }
        weakerShown = ordered(results.weaker)
        folderChoices = isCode ? [] : Self.folderChoices(strongShown + weakerShown, roots: roots(), chosen: folder)
        if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
    }

    private static func items(_ rows: [ResultRow]) -> [OrderingItem] {
        rows.enumerated().map {
            OrderingItem(path: $1.id, name: $1.name, modified: $1.modified.timeIntervalSince1970, size: $1.size,
                         order: $0)
        }
    }

    /// Each searched folder, then the folders inside it that hold results, each with how many it holds. The folder
    /// chosen stays listed even when nothing is in it now.
    static func folderChoices(_ rows: [ResultRow], roots: [String], chosen: String?) -> [FolderChoice] {
        var choices: [FolderChoice] = []
        for root in roots.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let inside = rows.filter { $0.id.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
            choices.append(FolderChoice(path: root, title: (root as NSString).lastPathComponent, count: inside.count,
                                        depth: 0))
            var folders: [String: Int] = [:]
            for row in inside {
                let parent = (row.id as NSString).deletingLastPathComponent
                if parent != root { folders[parent, default: 0] += 1 }
            }
            choices += folders.map { path, count in
                FolderChoice(path: path, title: LocationText.breadcrumb(path: path + "/x", root: root), count: count,
                             depth: 1)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        if let chosen, !choices.contains(where: { $0.path == chosen }) {
            choices.append(FolderChoice(path: chosen, title: (chosen as NSString).lastPathComponent, count: 0, depth: 1))
        }
        return choices
    }

    private func run() {
        generation += 1
        let current = generation
        task?.cancel()
        navigated = false
        refreshCategories()
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = isCode
        let text = CodeQuery.text(of: typed) ?? typed
        codePhase = nil
        guard !typed.isEmpty else {
            results = .empty
            counts = [:]
            hasResults = false
            arrange()
            return
        }
        if code, !engine.hasCode || text.isEmpty {
            results = .empty
            counts = [:]
            hasResults = false
            codePhase = engine.hasCode ? .codeHint : .codeOff
            arrange()
            return
        }
        // Only the words are embedded: a `tag:` token is a filter while AI is on, not part of what's meant.
        let words = code || TagFilter.lookup == nil ? text : TagQuery.split(text).text
        let category = isCategoryView
        engine.prewarm()
        if !words.isEmpty { engine.embedAhead(words, code: code) }
        let filter = self.filter
        let showAt = ContinuousClock.now + SearchPanelController.typingPause
        if code {
            task = Task {
                let vector = await engine.embedQuery(text, code: true)
                guard !Task.isCancelled, current == generation else { return }
                let hits = await engine.search(text, vector: vector, prefixLast: false, limit: 120, code: true)
                try? await Task.sleep(until: showAt, tolerance: .milliseconds(1), clock: .continuous)
                guard !Task.isCancelled, current == generation else { return }
                counts = [.code: Searcher.strongCount(hits)]
                results = ResultSet(hits, query: text, roots: roots())
                showWeaker = false
                arrange()
                hasResults = true
                log("window: code \"\(text)\": \(results.ranked.count) results + \(results.weaker.count) weaker")
            }
            return
        }
        let scope = self.scope
        let limit: Int? = category ? nil : 120   // a category is listed whole
        task = Task {
            let vector = words.isEmpty ? nil : await engine.embedQuery(words)
            guard !Task.isCancelled, current == generation else { return }
            let all = await engine.search(text, vector: vector, prefixLast: false, limit: limit, scope: scope)
            let shown = filter == nil ? all : await engine.search(text, vector: vector, prefixLast: false,
                                                                    kinds: filter!.kinds, limit: limit, scope: scope)
            try? await Task.sleep(until: showAt, tolerance: .milliseconds(1), clock: .continuous)
            guard !Task.isCancelled, current == generation else { return }
            var counts: [ResultGroupKind: Int] = [:]
            for hit in all.prefix(Searcher.strongCount(all)) { counts[ResultGroupKind(hit.kind), default: 0] += 1 }
            self.counts = counts
            results = ResultSet(shown, query: words, roots: roots())
            if category {   // why each one is listed: "In Invoice"
                let name = categories.first { isSelected(category: $0) } ?? selectedTags.first?.capitalized
                results.ranked = results.ranked.map { var row = $0; row.category = name; return row }
            }
            showWeaker = false
            arrange()
            hasResults = true
            log("window: \"\(text)\"\(filter.map { " in \($0.title)" } ?? ""): \(results.ranked.count) results "
                + "+ \(results.weaker.count) weaker (embedded \"\(words)\"\(folder.map { ", folder \($0)" } ?? "")"
                + "\(dateBucket.map { ", \($0.rawValue)" } ?? ""), sort \(effectiveSort.rawValue)"
                + "\(grouped ? ", grouped" : ""))")
        }
    }
}

// MARK: Views

struct SearchWindowView: View {
    @Bindable var search: SearchModel
    let model: AppModel
    let app: AppController
    @State private var fieldFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Self.gridGround)
                if search.showsPreview, let row = search.selectedRow, search.hasResults {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            PreviewPane(row: row, imageSize: CGSize(width: 292, height: 230),
                                        open: { search.open(row) })
                            PreviewActions(row: row, open: { search.open(row) },
                                           reveal: { NSWorkspace.shared.activateFileViewerSelecting([row.url]) },
                                           addToShelf: addToShelf(row.url))
                        }
                        .padding(24)
                    }
                    .frame(width: 340)
                    .background(Theme.ground)
                }
            }
            statusBar
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 820, minHeight: 520)
        .nookWindow()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image(nook: search.isCode ? .code : .search)
                        .nookIcon(size: search.isCode ? 16 : 18)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    SearchField(text: $search.query, fontSize: 17, placeholder: placeholder,
                                onMake: { search.field = $0 }, onFocus: { fieldFocused = $0 })
                    if !search.query.isEmpty {
                        Button {
                            search.startOver()
                        } label: {
                            Image(nook: .circleX).nookIcon(size: 16, weight: .medium)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.textSecondary)
                        .help("Clear")
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(Pill().fill(Theme.surfaceRaised))
                .overlay(Pill().strokeBorder(Theme.focus, lineWidth: 2).opacity(fieldFocused ? 1 : 0))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: fieldFocused)
                NookIconButton(.panelRight, label: search.showsPreview ? "Hide Preview" : "Show Preview") {
                    search.showsPreview.toggle()
                }
                NookIconButton(.settings, label: "Settings (⌘,)") { app.showSettings() }
            }
            .padding(.leading, 70)   // beside the window buttons
            .frame(height: 52)
            KindFilters(search: search, showsCode: model.hasCode)
            FilterBar(search: search)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    @ViewBuilder private var content: some View {
        if !model.hasFolders {
            VStack(spacing: 0) {
                BrandMark()
                Text("Choose folders to search")
                    .font(.nookDisplay(26))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 18)
                Text("Nookshaw only looks where you tell it to.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 6)
                Button("Choose Folders…") { app.chooseFolders() }
                    .buttonStyle(.nook(.primary, size: .large))
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 18)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchHome(search: search, model: model, engine: app.engine)
        } else if let phase = search.codePhase {
            CodeOffOrHint(phase: phase, search: search) { app.chooseCodeFolders() }
        } else if !search.hasResults {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if search.results.isEmpty, search.hasFilters, !search.isCode {
            NookEmptyState(icon: .search, title: "Nothing matches these filters",
                           message: "Nothing with " + filterNames.joined(separator: ", ") + ". Clear them to see more.",
                           actionTitle: "Clear filters") { search.clearFilters() }
                .frame(maxWidth: 520)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if search.results.isEmpty {
            NookEmptyState(icon: search.isCode ? .code : .search,
                           title: "No good matches for “\(search.query.trimmingCharacters(in: .whitespaces))”",
                           message: search.isCode ? "Try saying what the code does, or a name that's in it."
                               : "Try describing what's in it: what you'd see or hear, or words you remember.")
                .frame(maxWidth: 520)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if search.isCode {
            CodeResultsList(search: search)
        } else {
            ResultsGrid(search: search)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let progress = model.progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.mini)
            } else if upToDate {
                Circle().fill(Theme.on).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            // What's indexed: a click shows the folders and their progress.
            Button(model.statusLine + (upToDate ? " · up to date" : "")) { app.showSettings(.folders) }
                .buttonStyle(.plain)
                .lineLimit(1)
                .help("Folders and indexing")
            Spacer()
            if search.hasResults, !search.query.isEmpty {
                Text(model.resultsCaveat ?? resultCount).lineLimit(1)
            }
            if let version = model.updateAvailable {
                Button {
                    app.updates.checkNow()
                } label: {
                    Label { Text("Nookshaw \(version) is available") } icon: { Image(nook: .download).nookIcon(size: 12) }
                        .foregroundStyle(Theme.accentText)
                }
                .buttonStyle(.plain)
                .help("See what's new and update")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 20)
        .frame(height: 36)
        .background(Self.footerBand)
    }

    private static let gridGround = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.Role.surfaceRaised.pair.light, dark: Palette.Role.surface.pair.dark),
        name: "searchGridGround"))

    private static let footerBand = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.neutral[200], dark: Palette.neutral[900]), name: "searchFooterBand"))

    /// Nothing waiting and nothing being read: "13 files indexed" is the whole of it.
    private var upToDate: Bool {
        let status = model.status
        return model.hasFolders && model.progress == nil && model.download.isReady && status.activity == .idle
            && status.code.indexing == nil && status.pending == 0 && status.unfinished == 0 && !status.paused
            && status.heldUntil == nil
    }

    /// The shelf's own Add to Shelf menu item, run as the button's action (the result menu offers the same one).
    private func addToShelf(_ url: URL) -> (() -> Void)? {
        guard let item = app.shelf?.resultItems(url).first, let action = item.action else { return nil }
        return { NSApp.sendAction(action, to: item.target, from: item) }
    }

    /// Examples of what to type: code's with the Code chip on, and one of them with code search on (as the panel's).
    private var placeholder: String {
        if search.filter == .code { return "Describe the code — “retry a request with backoff”, a name in it…" }
        return model.hasCode ? "Describe it — “zebra in a video”, “code: retry with backoff”…"
            : SearchPanelController.placeholder
    }

    /// The active filters, for the empty state: "Invoice, in Downloads, this month".
    private var filterNames: [String] {
        var names = search.selectedTags.map { $0.capitalized }
        if let folder = search.folder { names.append("in " + (folder as NSString).lastPathComponent) }
        if let date = search.dateBucket { names.append(date.title.lowercased()) }
        return names
    }

    private var resultCount: String {
        if search.isCategoryView {
            let count = search.results.ranked.count + search.results.weaker.count
            return count == 1 ? "1 file" : "\(count) files"
        }
        let count = search.results.ranked.count
        return (count == 1 ? "1 result" : "\(count) results")
            + (search.results.weaker.isEmpty ? "" : " · \(search.results.weaker.count) weaker")
    }
}

/// All · Screenshots 4 · Images 9 · …: what the query found of each kind as pills; click to see only that kind. A kind
/// with nothing found uses secondary text but can still be chosen. With code search on, Code after them: a search of code alone
/// (as "code:" is).
private struct KindFilters: View {
    @Bindable var search: SearchModel
    var showsCode = false

    var body: some View {
        HStack(spacing: 8) {
            pill(title: "All", icon: .layers, count: nil, selected: search.filter == nil && !search.isCode) {
                search.filter = nil
            }
            ForEach(ResultGroupKind.files, id: \.self) { kind in
                pill(title: kind.title, icon: kind.icon, count: search.isCode ? nil : search.counts[kind] ?? 0,
                     selected: search.filter == kind && !search.isCode) {
                    search.filter = search.filter == kind ? nil : kind
                }
            }
            if showsCode {
                Rectangle().fill(Theme.divider).frame(width: 1, height: 18).padding(.horizontal, 4)
                pill(title: "Code", icon: .code, count: search.isCode ? search.counts[.code] : nil,
                     selected: search.isCode, shortcut: 7) {
                    search.filter = search.filter == .code ? nil : .code
                }
            }
        }
    }

    private func pill(title: String, icon: NookIcon?, count: Int?, selected: Bool, shortcut: Int? = nil,
                      action: @escaping () -> Void) -> some View {
        let number = shortcut ?? (ResultGroupKind.files.firstIndex { $0.title == title }).map { $0 + 2 } ?? 1
        let counted = search.hasResults && !search.query.isEmpty
        return Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(nook: icon).nookIcon(size: 13) }
                Text(title)
                if let count, counted, count > 0 {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(selected ? Theme.onAccent : Theme.textSecondary)
                }
            }
        }
        .buttonStyle(KindPillStyle(selected: selected, empty: counted && count == 0))
        .help("\(title) (⌘\(number))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(count.map { counted ? "\($0) found" : "" } ?? "")
    }
}

/// A kind filter: terracotta while selected, sand otherwise, secondary text when it found nothing.
private struct KindPillStyle: ButtonStyle {
    let selected: Bool
    let empty: Bool

    func makeBody(configuration: Configuration) -> some View {
        KindPill(configuration: configuration, selected: selected, empty: empty)
    }
}

private struct KindPill: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let empty: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.system(size: 14, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Theme.onAccent : empty ? Theme.textSecondary : Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Pill().fill(fill))
            .contentShape(Pill())
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        if selected { return configuration.isPressed ? Theme.accentFillPressed : Theme.accentFill }
        return configuration.isPressed ? Theme.text.opacity(0.14) : hovering ? Theme.text.opacity(0.07) : Theme.surface
    }
}

/// Under the kind pills: the AI's categories as pills (while AI is on and some have files), then the Folder, Date and
/// Sort menus and Group by folder; the Folder and Date in use as tags that clear them one at a time. Code search has
/// none of these.
private struct FilterBar: View {
    @Bindable var search: SearchModel

    var body: some View {
        if !search.isCode, !search.categories.isEmpty || !search.query.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if !search.categories.isEmpty {
                        categoryPills
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Categories")
                    }
                    Spacer(minLength: 8)
                    if !search.query.isEmpty { menus }
                }
                if search.folder != nil || search.dateBucket != nil { active }
            }
        }
    }

    /// As many pills as fit, then "+N more" with the rest in a menu. The selected category always keeps its pill.
    private var categoryPills: some View {
        let all = search.categories
        return ViewThatFits(in: .horizontal) {
            ForEach(Array((0...all.count).reversed()), id: \.self) { fitting in
                let (shown, rest) = Self.split(all, showing: fitting, keeping: all.first { search.isSelected(category: $0) })
                HStack(spacing: 8) {
                    ForEach(shown, id: \.self) { category($0) }
                    if !rest.isEmpty { more(rest, after: !shown.isEmpty) }
                }
                .fixedSize()
            }
        }
    }

    /// The first `count` categories, with `selected` swapped in for the last of them when it would be hidden.
    static func split(_ all: [String], showing count: Int, keeping selected: String?) -> (shown: [String], rest: [String]) {
        var shown = Array(all.prefix(count))
        if let selected, count > 0, !shown.contains(selected) { shown[shown.count - 1] = selected }
        return (shown, all.filter { !shown.contains($0) })
    }

    private func more(_ rest: [String], after shown: Bool) -> some View {
        Menu {
            ForEach(rest, id: \.self) { name in
                Button("\(name)  \(search.categoryCounts[name] ?? 0)") { search.toggle(category: name) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(shown ? "+\(rest.count) more" : "\(rest.count) categories")
                Image(nook: .chevronDown).nookIcon(size: 12).foregroundStyle(Theme.textSecondary)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(KindPillStyle(selected: false, empty: false))
        .fixedSize()
        .help(rest.joined(separator: ", "))
        .accessibilityLabel("\(rest.count) more categories")
    }

    private func category(_ name: String) -> some View {
        let selected = search.isSelected(category: name)
        let count = search.categoryCounts[name] ?? 0
        return Button { search.toggle(category: name) } label: {
            HStack(spacing: 6) {
                Text(name)
                Text("\(count)").monospacedDigit()
                    .foregroundStyle(selected ? Theme.onAccent : Theme.textSecondary)
            }
        }
        .buttonStyle(KindPillStyle(selected: selected, empty: count == 0))
        .help(selected ? "Show every category" : "Show only \(name) files (tag:\(name.lowercased()))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("\(name), \(count) files")
    }

    private var menus: some View {
        HStack(spacing: 8) {
            NookSelect("Folder", selection: $search.folder, options: [nil] + search.folderChoices.map(\.path),
                       icon: .folder) { path in
                guard let path else { return "All folders" }
                guard let choice = search.folderChoices.first(where: { $0.path == path }) else {
                    return (path as NSString).lastPathComponent
                }
                return (choice.depth > 0 ? "   " : "") + choice.title + "  \(choice.count)"
            }
            .help(search.folder ?? "All folders")
            NookSelect("Date", selection: $search.dateBucket, options: [nil] + DateBucket.allCases, icon: .calendar) {
                $0?.title ?? "Any time"
            }
            NookSelect("Sort", selection: Binding(get: { search.effectiveSort }, set: { search.sortChoice = $0 }),
                       options: ResultSort.allCases) { "Sort: \($0.title)" }
            NookIconButton(.layers, label: search.grouped ? "Don't group by folder" : "Group by folder",
                           kind: search.grouped ? .secondary : .ghost) { search.grouped.toggle() }
                .accessibilityAddTraits(search.grouped ? .isSelected : [])
        }
    }

    /// The Folder and Date in use, each with its own ×.
    private var active: some View {
        HStack(spacing: 8) {
            if let folder = search.folder {
                NookTag(folderTitle(folder), style: .accent, icon: .folder, label: "Folder filter \(folderTitle(folder))",
                        remove: { search.folder = nil }, removeHelp: "Show all folders")
                    .help(folder)
            }
            if let date = search.dateBucket {
                NookTag(date.title, style: .accent, icon: .calendar, label: "Date filter \(date.title)",
                        remove: { search.dateBucket = nil }, removeHelp: "Any time")
            }
        }
    }

    private func folderTitle(_ path: String) -> String {
        search.folderChoices.first { $0.path == path }?.title ?? (path as NSString).lastPathComponent
    }
}

/// A folder group's heading: its short location, how many files, the full path on hover.
private struct FolderGroupHeader: View {
    let group: SearchModel.ShownGroup

    var body: some View {
        HStack(spacing: 8) {
            Image(nook: .folder).nookIcon(size: 14).foregroundStyle(Theme.textSecondary)
            Text(group.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(group.rows.count)").monospacedDigit().foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .font(.system(size: 13))
        .padding(.top, 8)
        .help(tildePath(group.folder))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel("\(group.title), \(group.rows.count) files")
    }
}

private struct ResultsGrid: View {
    @Bindable var search: SearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let cell = CGSize(width: 176, height: 150)

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cell.width, maximum: 230), spacing: 20)],
                              alignment: .leading, spacing: 20) {
                        if search.groups.isEmpty {
                            ForEach(search.strongShown) { row in cell(row) }
                        } else {
                            ForEach(search.groups) { group in
                                Section {
                                    ForEach(group.rows) { row in cell(row) }
                                } header: {
                                    FolderGroupHeader(group: group)
                                }
                            }
                        }
                    }
                    .padding(24)
                    if !search.weakerShown.isEmpty {
                        WeakerToggle(count: search.weakerShown.count, expanded: search.showWeaker) {
                            search.showWeaker.toggle()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        if search.showWeaker {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cell.width, maximum: 230),
                                                         spacing: 20)], alignment: .leading, spacing: 20) {
                                ForEach(search.weakerShown) { row in cell(row).opacity(0.85) }
                            }
                            .padding(24)
                        }
                    }
                }
                .onChange(of: search.selection) { _, id in
                    if let id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
            .onAppear { updateColumns(geometry.size.width) }
            .onChange(of: geometry.size.width) { _, width in updateColumns(width) }
        }
    }

    private func updateColumns(_ width: CGFloat) {
        search.columns = max(1, Int((width - 48 + 20) / (Self.cell.width + 20)))
    }

    private func cell(_ row: ResultRow) -> some View {
        GridCell(row: row, selected: row.id == search.selectedRow?.id)
            .id(row.id)
            .overlay(FileDragArea(url: row.url, openTitle: row.openTitle, onClick: { search.select(row) },
                                  onOpen: { search.open(row) }))
    }
}

private struct GridCell: View {
    let row: ResultRow
    let selected: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            // A fixed box the picture fills and is clipped to: a picture's own shape must never size the cell.
            Theme.surface
                .frame(height: 150)
                .frame(maxWidth: .infinity)
                .overlay {
                    if row.kind == .audio {
                        Image(nook: .audioLines)
                            .nookIcon(size: 34, weight: .regular)
                            .foregroundStyle(Theme.accent)
                    } else {
                        MomentThumbnail(row: row)
                    }
                }
                .clipShape(shape)
            .overlay(alignment: .topLeading) {
                if row.kind != .image && row.kind != .screenshot && !row.kind.showsTextTile {
                    Image(nook: row.kind.icon)
                        .nookIcon(size: 10)
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Circle().fill(reduceTransparency ? Theme.swatch(Palette.neutral[900])
                                                                     : .black.opacity(0.5)))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let place = row.place { PlaceBadge(text: place, onImage: true).padding(8) }
            }
            // The selection: a terracotta ring around the tile.
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md + 3, style: .continuous)
                .strokeBorder(selected ? Theme.accent : .clear, lineWidth: 3)
                .padding(-3))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                LocationLabel(row, showsIcon: false)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.kind.title), \(row.name), in \(row.location), \(row.reason)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Code results, one under another: the file, where in its repo, the lines that matched, and why.
private struct CodeResultsList: View {
    @Bindable var search: SearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(search.results.ranked) { row in item(row) }
                    if !search.results.weaker.isEmpty {
                        WeakerToggle(count: search.results.weaker.count, expanded: search.showWeaker) {
                            search.showWeaker.toggle()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        if search.showWeaker {
                            ForEach(search.results.weaker) { row in item(row).opacity(0.85) }
                        }
                    }
                }
                .padding(16)
            }
            .onChange(of: search.selection) { _, id in
                if let id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
            .onAppear { search.columns = 1 }
        }
    }

    private func item(_ row: ResultRow) -> some View {
        CodeResultRow(row: row, selected: row.id == search.selectedRow?.id)
            .id(row.id)
            .overlay(FileDragArea(url: row.url, openTitle: row.openTitle, onClick: { search.select(row) },
                                  onOpen: { search.open(row) }))
    }
}

private struct CodeResultRow: View {
    let row: ResultRow
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ThumbnailView(url: row.url, side: 30, iconOnly: true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let place = row.place { PlaceBadge(text: place) }
                    LocationLabel(row, showsIcon: false)
                }
                if let excerpt = row.excerpt {
                    Text(highlighted(excerpt, size: 11))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .selectableRow(isSelected: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code, \(row.name), in \(row.location), \(row.reason)")
    }
}

/// "code:" typed without code search on (how to turn it on), or with nothing after it (what to type).
private struct CodeOffOrHint: View {
    let phase: SearchPhase
    let search: SearchModel
    let chooseFolders: () -> Void

    var body: some View {
        Group {
            if phase == .codeOff {
                NookEmptyState(icon: .code, title: "Code search is off",
                               message: "Nookshaw can find code by what it does, in the folders you pick. Code gets an "
                                   + "index of its own and never shows up in other searches.",
                               actionTitle: "Choose Code Folders…", action: chooseFolders)
            } else {
                NookEmptyState(icon: .code, title: "Search your code",
                               message: "Say what the code does, or type a name that's in it.")
            }
        }
        .frame(maxWidth: 520)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A grid cell's picture: the video frame or PDF page that matched (from the preview cache), else Quick Look's; a
/// document's text tile, or a PDF's when it has no picture.
private struct MomentThumbnail: View {
    let row: ResultRow
    @State private var image: NSImage?
    @State private var loaded = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if row.kind.showsTextTile || loaded && image == nil && row.kind == .pdf {
                ResultTextTile(row: row)
            } else if let image {
                // A page shows its top (its title), anything else its middle.
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: row.page == nil ? .center : .top)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: row.url.path))
                    .resizable()
                    .frame(width: 56, height: 56)
            }
        }
        .task(id: row.previewKey) {
            guard !row.kind.showsTextTile else { return }
            let side: CGFloat = 230
            image = Previews.shared.cached(row, side: side)
            if image == nil { image = await Previews.shared.load(row, side: side, scale: scale) }
            loaded = true
        }
    }
}

struct WeakerToggle: View {
    let count: Int
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(nook: .chevronRight)
                    .nookIcon(size: 13, weight: .bold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(expanded ? "Weaker matches" : "\(count) weaker \(count == 1 ? "match" : "matches")")
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Theme.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Nothing typed yet: the app's mark (not a magnifier, which reads as a second search field), a pointer to the field
/// above, examples to click (each with the kind it finds), what's in the index, and the shortcut. A click anywhere else
/// puts the cursor in the field.
private struct SearchHome: View {
    let search: SearchModel
    let model: AppModel
    let engine: Engine
    @State private var kinds: [FileKind: Int] = [:]

    private static let examples: [(text: String, kind: ResultGroupKind)] = [
        ("a screenshot of an error message", .screenshots), ("receipt", .documents), ("whiteboard notes", .images),
        ("someone laughing", .audio), ("a dog on the beach", .video), ("slides about the budget", .documents),
    ]

    var body: some View {
        VStack(spacing: 0) {
            BrandMark()
            Text("Describe it. Dig it up.")
                .font(.nookDisplay(30))
                .foregroundStyle(Theme.text)
                .padding(.top, 18)
            Text("Type what you remember in the search field above: what's in it, what it looks or sounds like, or "
                 + "words from it.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(.top, 6)
            Text("TRY")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 26)
            FlowRow(spacing: 8) {
                ForEach(examples, id: \.text) { example in
                    PillToggleChip(example.text, icon: example.kind.icon) { search.query = example.text }
                        .help("Search for “\(example.text)”")
                }
            }
            .frame(maxWidth: 560)
            .padding(.top, 8)
            VStack(spacing: 8) {
                if !kinds.isEmpty {
                    HStack(spacing: 8) {
                        KindCounts(counts: kinds)
                        Text("in \(folders)")
                    }
                } else if model.status.searchable > 0 {
                    Text("\(model.status.searchable.formatted()) files to search in \(folders)")
                }
                if let hotkey = model.hotkey {
                    HStack(spacing: 6) {
                        Keycaps(caps: hotkey.caps, size: 10)
                        Text("opens Nookshaw from any app")
                    }
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .padding(.top, 30)
        }
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { search.focusField() }
        .task(id: model.status.files) {
            var counts: [FileKind: Int] = [:]
            for summary in await engine.rootSummaries() { counts.merge(summary.kinds, uniquingKeysWith: +) }
            kinds = counts
        }
    }

    /// With code search on, one of code's too.
    private var examples: [(text: String, kind: ResultGroupKind)] {
        Self.examples + (model.hasCode ? [("code: where the settings are saved", .code)] : [])
    }

    private var folders: String {
        let names = model.settings.roots.map(\.lastPathComponent)
        return names.count <= 3 ? names.formatted(.list(type: .and)) : "\(names.count) folders"
    }
}

/// The app's icon on a soft terracotta glow: the window's empty states.
private struct BrandMark: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 84, height: 84)
            .nookShadow(.md)
            .background {
                Circle()
                    .fill(RadialGradient(colors: [Theme.accent.opacity(0.18), Theme.on.opacity(0.08), .clear],
                                         center: .center, startRadius: 0, endRadius: 150))
                    .frame(width: 300, height: 300)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

/// Lays children out in rows, wrapping like text; each row centred, or from the left edge with `leading`.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var leading = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX + (leading ? 0 : (bounds.width - row.width) / 2)
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.items.isEmpty {
                rows.append(current)
                current = ([index], size.width, size.height)
            } else {
                current = (current.items + [index], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

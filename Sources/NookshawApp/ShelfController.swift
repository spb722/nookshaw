import AppKit
import NookshawKit
import Observation
import UniformTypeIdentifiers

/// The drop shelf: a floating window that holds files (as references), text, images and links until you drag them
/// out. All disk work (the list, bookmarks, the missing check) happens on the shelf's own queue, and only when you
/// show the shelf, drop on it or act on it: no timer, no watcher, nothing while it's hidden.
@Observable
final class ShelfController {
    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored let settings: ShelfSettings
    private(set) var entries: [ShelfEntry] = []
    var selection: Set<UUID> = []
    /// A short note under the items: a refused drop, a full shelf.
    var message: String?
    /// Clear Shelf asks first, in the window.
    var confirmingClear = false
    /// Whether it's showing (in `-debugOffscreen` runs the window is built and drawn but never ordered in).
    private(set) var isShown = false
    /// The missing check since the shelf was last shown is in (debug runs wait for it before the snapshot).
    private(set) var checked = false
    @ObservationIgnored private var anchor: UUID?
    @ObservationIgnored private let worker: ShelfWorker
    @ObservationIgnored private var window: ShelfWindowController?

    init(app: AppController, settings: ShelfSettings = .load()) {
        self.app = app
        self.settings = settings
        worker = ShelfWorker(directory: settings.directory)
        ResultMenu.extraActions.append { [weak self] url in self?.resultItems(url) ?? [] }
        if let button = app.statusMenu.button { ShelfStatusDropView.attach(to: button, shelf: self) }
        log("shelf: \(settings.isolated ? "isolated at \(settings.directory.path)" : "ready"), hidden until asked")
    }

    // MARK: Showing

    func toggle() {
        if isShown { hide() } else { show() }
    }

    /// Shows the shelf without taking the keyboard from the app you're in, then checks for missing files.
    func show() {
        let window = self.window ?? ShelfWindowController(shelf: self)
        self.window = window
        let wasShown = isShown
        isShown = true
        checked = false
        if !AppController.offscreen { window.show() }
        if !wasShown {
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
            log("shelf: shown (level \(window.panel.level == .floating ? "floating" : "\(window.panel.level.rawValue)"), "
                + "all Spaces \(window.panel.collectionBehavior.contains(.canJoinAllSpaces) ? "yes" : "no"), "
                + "Nookshaw active \(NSApp.isActive ? "yes" : "no"), key \(window.panel.isKeyWindow ? "yes" : "no"), "
                + "frontmost \(front))")
        }
        refresh()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        confirmingClear = false
        message = nil
        window?.hide()
        log("shelf: hidden")
    }

    /// The window, once it was first shown (debug hooks look at it).
    var panel: NSPanel? { window?.panel }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window?.panel, to: url)
    }

    /// The missing check: bookmarks first, then paths, renamed files followed. Only on show and after drops (and for
    /// `nook shelf list`, which waits for `done`).
    func refresh(then done: @escaping @MainActor @Sendable () -> Void = {}) {
        let started = Date()
        worker.perform({ try $0.refreshMissing() }) { [weak self] result, entries in
            guard let self else { return }
            if case .failure(let error) = result { log("shelf: check failed: \(error)") }
            publish(entries)
            checked = true
            log("shelf: checked \(entries.count) items (\(entries.filter(\.isMissing).count) missing) in "
                + "\(Int(Date().timeIntervalSince(started) * 1000)) ms")
            done()
        }
    }

    // MARK: Adding

    /// Adds what was dropped or chosen, in order; the same file or link twice stays one item. `showing`: show the shelf
    /// afterwards (a drop on the menubar icon). `done` runs once the items are in, with how many were new.
    func add(_ drops: [ShelfDrop], from source: String, showing: Bool = false,
             then done: @escaping @MainActor @Sendable (_ added: Int) -> Void = { _ in }) {
        guard !drops.isEmpty else { return }
        worker.perform({ store -> (added: Int, problem: String?) in
            let before = store.items.count
            var problem: String?
            for drop in drops {
                do {
                    switch drop {
                    case .file(let url): try store.addFile(url)
                    case .link(let url): try store.addLink(url)
                    case .text(let text): try store.addText(text)
                    case .image(let data, let ext):
                        let image = ShelfDrop.stored(data, ext)
                        try store.addImage(image.data, fileExtension: image.ext)
                    }
                } catch {
                    problem = problem ?? error.localizedDescription
                    log("shelf: couldn't add \(drop.summary): \(error.localizedDescription)")
                    if error as? ShelfStoreError == .itemLimit { break }
                }
            }
            return (store.items.count - before, problem)
        }) { [weak self] result, entries in
            guard let self else { return }
            publish(entries)
            var added = 0
            switch result {
            case .success(let outcome):
                added = outcome.added
                message = outcome.problem
                log("shelf: \(source) added \(outcome.added) of \(drops.count) (\(entries.count) items)")
            case .failure(let error):
                message = error.localizedDescription
                log("shelf: \(source) failed: \(error)")
            }
            if showing && !isShown { show() } else if isShown { refresh() }
            done(added)
        }
    }

    // MARK: Selection

    /// A click on an item: alone, Command toggles it, Shift selects the range from the last click.
    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let anchor, let from = index(anchor), let to = index(id) {
            selection = Set(entries[min(from, to)...max(from, to)].map(\.id))
        } else if modifiers.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = id
        } else {
            selection = [id]
            anchor = id
        }
    }

    func selectAll() {
        selection = Set(entries.map(\.id))
    }

    /// What a drag from `id` carries: the selection if it's part of it, else just that item; never a missing one.
    func dragged(from id: UUID) -> [ShelfEntry] {
        let ids = selection.contains(id) ? selection : [id]
        return entries.filter { ids.contains($0.id) && !$0.isMissing }
    }

    var draggable: [ShelfEntry] { entries.filter { !$0.isMissing } }

    private func index(_ id: UUID) -> Int? { entries.firstIndex { $0.id == id } }

    // MARK: Removing

    /// Takes the selected items off the shelf. User files are never touched; only saved text and image drops go.
    func removeSelected() {
        remove(selection)
    }

    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        worker.perform({ try $0.remove(ids: ids) }) { [weak self] result, entries in
            guard let self else { return }
            if case .failure(let error) = result { message = error.localizedDescription }
            publish(entries)
            log("shelf: removed \(ids.count) (\(entries.count) items)")
        }
    }

    func clear(then done: @escaping @MainActor @Sendable () -> Void = {}) {
        confirmingClear = false
        worker.perform({ try $0.clear() }) { [weak self] result, entries in
            guard let self else { return }
            if case .failure(let error) = result { message = error.localizedDescription }
            publish(entries)
            log("shelf: cleared (\(entries.count) items)")
            done()
        }
    }

    private func publish(_ entries: [ShelfEntry]) {
        self.entries = entries
        selection.formIntersection(entries.map(\.id))
        if let anchor, !selection.contains(anchor) { self.anchor = nil }
    }

    // MARK: Menus

    /// The menubar menu's Drop Shelf item, ticked while the shelf shows.
    func menuItems() -> [NSMenuItem] {
        let item = ActionMenuItem("Drop Shelf") { [weak self] in self?.toggle() }
        item.state = isShown ? .on : .off
        if let combo = app.hotkeys.combo(.dropShelf), let (key, modifiers) = combo.menuEquivalent {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
        }
        return [item]
    }

    /// A result's Add to Shelf (`ResultMenu.extraActions`).
    func resultItems(_ url: URL) -> [NSMenuItem] {
        guard url.isFileURL else { return [] }
        return [ActionMenuItem("Add to Shelf") { [weak self] in self?.add([.file(url)], from: "Add to Shelf") }]
    }

    /// An item's right-click menu.
    func itemMenu(_ entry: ShelfEntry) -> NSMenu {
        if !selection.contains(entry.id) { click(entry.id, modifiers: []) }
        let menu = NSMenu()
        if let url = entry.openURL {
            menu.addItem(ActionMenuItem("Open") { NSWorkspace.shared.open(url) })
            if entry.item.kind == .file {
                menu.addItem(ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            }
            menu.addItem(.separator())
        }
        let count = selection.count
        menu.addItem(ActionMenuItem(count > 1 ? "Remove \(count) Items from Shelf" : "Remove from Shelf") { [weak self] in
            self?.removeSelected()
        })
        return menu
    }
}

extension AppController {
    /// Shows or hides the shelf (the menu, the hotkey, and later the terminal's `nook shelf`).
    func toggleShelf() {
        shelf.toggle()
    }

    /// Adds files to the shelf as references, as a drop would.
    func addToShelf(urls: [URL], showing: Bool = false) {
        shelf.add(urls.map(ShelfDrop.file), from: "addToShelf", showing: showing)
    }
}

/// One thing dropped on the shelf (or on the menubar icon), read off the pasteboard on the main thread.
nonisolated enum ShelfDrop: Sendable {
    case file(URL), link(URL), image(Data, String), text(String)

    static let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    static let heic = NSPasteboard.PasteboardType(UTType.heic.identifier)

    /// What the shelf and the menubar icon accept.
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, jpeg, heic, .tiff, .string]

    /// Each pasteboard item as its best kind: a file, else a web link, else an image, else text. A link to an image
    /// that comes with the image itself (a picture dragged from a browser) is the image. Items that are none of these
    /// are left out.
    static func read(_ pasteboard: NSPasteboard) -> [ShelfDrop] {
        (pasteboard.pasteboardItems ?? []).compactMap(read)
    }

    static func read(_ item: NSPasteboardItem) -> ShelfDrop? {
        if let string = item.string(forType: .fileURL), let url = URL(string: string), url.isFileURL {
            // Finder may send a file reference URL (file:///.file/id=…); the store wants the path.
            return .file((url as NSURL).filePathURL ?? url)
        }
        let link = item.string(forType: .URL).flatMap(URL.init(string:)).flatMap { $0.isFileURL || $0.scheme == nil ? nil : $0 }
        if let link, !ShelfStore.imageExtensions.contains(link.pathExtension.lowercased()) { return .link(link) }
        // TIFF (what screenshots and most apps put on the pasteboard) is huge, so the shelf's queue makes it PNG
        // (`stored`): never here on the main thread, and big ones are only decoded if they can fit.
        for (type, ext) in [(NSPasteboard.PasteboardType.png, "png"), (jpeg, "jpeg"), (heic, "heic"), (.tiff, "tiff")] {
            if let data = item.data(forType: type) { return .image(data, ext) }
        }
        if let link { return .link(link) }
        if let text = item.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }
        return nil
    }

    /// What the store keeps for an image drop, worked out on the shelf's queue: a TIFF as PNG, anything else as it
    /// came. A TIFF too big to fit even at a tenth of its size isn't decoded at all, so the store refuses it as too
    /// large; one that can't be converted is kept as the TIFF it is.
    static func stored(_ data: Data, _ ext: String) -> (data: Data, ext: String) {
        guard ext == "tiff", data.count <= ShelfStore.maximumDropBytes * 10,
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return (data, ext) }
        return (png, "png")
    }

    var summary: String {
        switch self {
        case .file(let url): "file \(url.lastPathComponent)"
        case .link(let url): "link \(url.host() ?? url.absoluteString)"
        case .image(let data, _): "image (\(data.count) bytes)"
        case .text(let text): "text (\(text.count) characters)"
        }
    }
}

/// A shelf item as the window shows it, worked out on the shelf's queue (a text's first line comes from its file).
nonisolated struct ShelfEntry: Identifiable, Equatable, Sendable {
    let item: ShelfItem
    let title: String
    let detail: String
    /// The file to picture and drag: the user's file or the saved drop. Nil for links and missing items.
    let fileURL: URL?
    let link: URL?

    var id: UUID { item.id }
    var isMissing: Bool { item.isMissing }

    /// What Open and double-click open: the file, or a link with an ordinary scheme. A dropped link to anything else
    /// (`javascript:`, a settings pane…) stays on the shelf and drags out, but Nookshaw doesn't open it.
    var openURL: URL? {
        guard !isMissing else { return nil }
        if let fileURL { return fileURL }
        guard let link, ["http", "https", "mailto", "ftp"].contains(link.scheme?.lowercased() ?? "") else { return nil }
        return link
    }

    init(_ item: ShelfItem, in store: ShelfStore) {
        self.item = item
        let url = store.url(for: item)
        switch item.kind {
        case .file:
            let path = item.path ?? ""
            title = (path as NSString).lastPathComponent
            detail = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            fileURL = url
            link = nil
        case .text:
            title = url.flatMap(Self.firstLine) ?? "Text"
            detail = "Text"
            fileURL = url
            link = nil
        case .image:
            title = "Image"
            detail = (item.storedFileName.map { ($0 as NSString).pathExtension.uppercased() } ?? "") + " image"
            fileURL = url
            link = nil
        case .link:
            let web = item.linkURL.flatMap(URL.init(string:))
            title = web?.host() ?? item.linkURL ?? "Link"
            detail = item.linkURL ?? ""
            fileURL = nil
            link = web
        }
    }

    /// The first line with words on it, from the start of a saved text drop.
    private static func firstLine(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 2048)) ?? Data(), as: UTF8.self)
        return head.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.prefix(120)) }
    }

    /// What a drag carries: a file as itself, where it is now (renamed or moved since the shelf last looked); text as
    /// its words and its saved file; an image as its data and its file; a link as its address (and as text). The words
    /// and the image data are only read when the drop asks for them (`ShelfDropProvider`), so starting a drag of many
    /// big images reads nothing.
    @MainActor var dragItem: DragOut.Item? {
        switch item.kind {
        case .file:
            guard !isMissing else { return nil }
            return ShelfStore.currentFileURL(item).map(DragOut.Item.file)
        case .text:
            guard let fileURL else { return nil }
            let pasteboardItem = NSPasteboardItem()
            ShelfDropProvider.provide(fileURL, as: .string, on: pasteboardItem)
            pasteboardItem.setString(fileURL.absoluteString, forType: .fileURL)
            return DragOut.Item(writer: pasteboardItem, image: NSWorkspace.shared.icon(for: .plainText))
        case .image:
            guard let fileURL else { return nil }
            let pasteboardItem = NSPasteboardItem()
            if let type = UTType(filenameExtension: fileURL.pathExtension) {
                ShelfDropProvider.provide(fileURL, as: NSPasteboard.PasteboardType(type.identifier), on: pasteboardItem)
            }
            pasteboardItem.setString(fileURL.absoluteString, forType: .fileURL)
            return DragOut.Item(writer: pasteboardItem, image: Thumbnails.shared.cached(fileURL, side: ThumbnailView.side)
                                ?? NSWorkspace.shared.icon(for: .image))
        case .link:
            guard let link else { return nil }
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setString(link.absoluteString, forType: .URL)
            pasteboardItem.setString(link.absoluteString, forType: .string)
            return DragOut.Item(writer: pasteboardItem, image: NSWorkspace.shared.icon(for: .url))
        }
    }
}

/// Reads a saved text or image drop only when a drop target asks for it.
final class ShelfDropProvider: NSObject, NSPasteboardItemDataProvider {
    private let fileURL: URL
    /// Held until the pasteboard is done with them: the pasteboard item doesn't promise to keep its providers.
    private static var live: Set<ShelfDropProvider> = []

    private init(_ fileURL: URL) {
        self.fileURL = fileURL
    }

    static func provide(_ fileURL: URL, as type: NSPasteboard.PasteboardType, on item: NSPasteboardItem) {
        let provider = ShelfDropProvider(fileURL)
        if item.setDataProvider(provider, forTypes: [type]) { live.insert(provider) }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .string {
            if let text = try? String(contentsOf: fileURL, encoding: .utf8) { item.setString(text, forType: type) }
        } else if let data = try? Data(contentsOf: fileURL) {
            item.setData(data, forType: type)
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        Self.live.remove(self)
    }
}

/// Owns the store on a serial queue: it's made there the first time the shelf is used (nothing is read at launch),
/// and every change and check runs there, then hands the items to the main thread.
nonisolated final class ShelfWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.spb722.Nookshaw.shelf", qos: .userInitiated)
    private let directory: URL
    private var store: ShelfStore?   // only touched on `queue`

    init(directory: URL) {
        self.directory = directory
    }

    func perform<T: Sendable>(_ body: @escaping @Sendable (ShelfStore) throws -> T,
                              then done: @escaping @MainActor @Sendable (Result<T, Error>, [ShelfEntry]) -> Void) {
        queue.async { [self] in
            let result: Result<T, Error>
            var entries: [ShelfEntry] = []
            do {
                let store = try opened()
                result = Result { try body(store) }
                entries = store.items.map { ShelfEntry($0, in: store) }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result, entries) } }
        }
    }

    private func opened() throws -> ShelfStore {
        if let store { return store }
        let made: ShelfStore
        do {
            made = try ShelfStore(baseDirectory: directory) { log("shelf: \($0)") }
        } catch {
            log("shelf: couldn't open the shelf at \(directory.path): \(error)")
            throw error
        }
        log("shelf: opened \(made.items.count) items from \(made.listURL.path)")
        store = made
        return made
    }
}

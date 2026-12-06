import AppKit
import NookshawKit

/// -debugShelf <png>           fill the shelf with fixture items (two files, one of them then deleted so it shows as
///                             missing, a text, a link and an image dropped as TIFF), show it (never on screen with
///                             -debugOffscreen), draw it into <png> and log the items with their missing flags. Only
///                             with -shelfDirectory <dir> (the fixtures go in <dir>-fixtures), never the real shelf
/// -debugShelfDrop a:b         add these files a second after launch, as a drop on the menubar icon would (the shelf
///                             shows), and log the items
/// -debugShelfMenu YES         choose Drop Shelf in the menu (shows it), log the menu, choose it again (hides it)
/// -debugShelfActions "click:0,cmd:2,shift:4,all,remove,clear,cancel,clear,confirm"   once the shelf shows, act on it
///                             as the mouse would (click, Command-click, Shift-click item N; Select All; Remove;
///                             Clear Shelf and its Cancel / Clear) and log the selection and the items after each
/// -debugShelfAddResult PATH|YES   run a result menu's Add to Shelf for PATH, or for -debugQuery's first result (YES)
/// -debugShelfStatusDrop a:b   drop these files on the menubar icon through a private pasteboard, and log what a
///                             click on the icon reaches (the button, not the drop view over it)
/// -debugShelfInternalDrop PATH   once the shelf shows, drop PATH on it as a search result dragged from Nookshaw would
///                             (a `FileDragView` source), then as one of the shelf's own items, and log what the
///                             source offers inside Nookshaw before, over and after the shelf, and what was taken
/// -debugShelfDragOut YES      once the shelf shows, rename its first file behind its back, build what dragging every
///                             item out would carry, write it to a private pasteboard and log what a drop target reads
/// -debugWindow shelf          show the shelf and snapshot it (to -debugSnapshot)
///
/// Every shelf hook needs -shelfDirectory <dir>: without it, it only logs that, so a dev run never changes (or even
/// opens) the real shelf.
extension DebugHooks {
    static let shelf = FeatureDebugHooks(
        drivesUI: ["debugShelf", "debugShelfDrop", "debugShelfMenu", "debugShelfStatusDrop", "debugShelfAddResult",
                   "debugShelfInternalDrop", "debugShelfDragOut"],
        windows: ["shelf": { _, app in
            guard DebugShelf.isolated(app) else {
                return DebugWindowPage(loaded: { true }, draw: { _ in throw DebugShelf.NotIsolated() })
            }
            app.shelf.show()
            return DebugWindowPage(loaded: { app.shelf.checked }, draw: { try app.shelf.snapshot(to: $0) },
                                   close: { app.shelf.hide() })
        }],
        run: { app in
            let defaults = UserDefaults.standard
            let keys = ["debugShelf", "debugShelfDrop", "debugShelfMenu", "debugShelfActions", "debugShelfAddResult",
                        "debugShelfStatusDrop", "debugShelfInternalDrop", "debugShelfDragOut"]
            guard keys.contains(where: { defaults.object(forKey: $0) != nil }), DebugShelf.isolated(app) else { return }
            if let path = defaults.string(forKey: "debugShelf") {
                DebugShelf.fixtures(app, snapshot: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            }
            if let paths = defaults.string(forKey: "debugShelfDrop") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    app.addToShelf(urls: DebugShelf.urls(paths), showing: true)
                    DebugShelf.whenChecked(app) { DebugShelf.logItems(app, "after drop") }
                }
            }
            if defaults.bool(forKey: "debugShelfMenu") {
                DebugShelf.menu(app)
            }
            if let actions = defaults.string(forKey: "debugShelfActions") {
                DebugShelf.whenChecked(app, wait: 30) {
                    DebugShelf.act(actions.split(separator: ",").map(String.init), app)
                }
            }
            if let target = defaults.string(forKey: "debugShelfAddResult") {
                DebugShelf.addResult(target, app)
            }
            if let paths = defaults.string(forKey: "debugShelfStatusDrop") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { DebugShelf.statusDrop(DebugShelf.urls(paths), app) }
            }
            if let path = defaults.string(forKey: "debugShelfInternalDrop") {
                DebugShelf.whenChecked(app, wait: 30) { DebugShelf.internalDrop(DebugShelf.urls(path)[0], app) }
            }
            if defaults.bool(forKey: "debugShelfDragOut") {
                DebugShelf.whenChecked(app, wait: 30) {
                    // After the fixtures' snapshot, so the rename doesn't show in it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { DebugShelf.dragOut(app) }
                }
            }
        })
}

@MainActor
private enum DebugShelf {
    struct NotIsolated: Error, CustomStringConvertible {
        var description: String { "the shelf hooks need -shelfDirectory <dir>" }
    }

    /// Whether the shelf is a dev one (`-shelfDirectory`); logs why not.
    static func isolated(_ app: AppController) -> Bool {
        if app.shelf.settings.isolated { return true }
        log("debug shelf: needs -shelfDirectory <dir>, so the real shelf is never touched; skipping the shelf hooks")
        return false
    }

    static func urls(_ paths: String) -> [URL] {
        paths.split(separator: ":").map { URL(fileURLWithPath: (String($0) as NSString).expandingTildeInPath) }
    }

    static func whenChecked(_ app: AppController, wait seconds: TimeInterval = 15, then body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            DebugHooks.waitUntil({ app.shelf.isShown && app.shelf.checked }, deadline: Date() + seconds, then: body)
        }
    }

    static func logItems(_ app: AppController, _ when: String) {
        let shelf = app.shelf!
        log("debug shelf: \(when): \(shelf.entries.count) items: " + shelf.entries.map { entry in
            "\(entry.title) [\(entry.item.kind.rawValue)\(entry.isMissing ? ", missing" : "")]"
        }.joined(separator: " | "))
    }

    static func logSelection(_ app: AppController, _ action: String) {
        let shelf = app.shelf!
        let selected = shelf.entries.filter { shelf.selection.contains($0.id) }.map(\.title)
        log("debug shelf: \(action) → selected [\(selected.joined(separator: ", "))], \(shelf.entries.count) items"
            + (shelf.confirmingClear ? ", asking to clear" : ""))
    }

    /// Two files (one deleted once it's on the shelf), a text, a link and a TIFF image, then the snapshot.
    static func fixtures(_ app: AppController, snapshot: URL) {
        let settings = app.shelf.settings
        let folder = URL(fileURLWithPath: settings.directory.path + "-fixtures")
        let files = ["Quarterly notes.txt", "Budget 2026.csv", "Old draft.txt"].map { folder.appendingPathComponent($0) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("Revenue up 4%\n".utf8).write(to: files[0])
            try Data("item,amount\nrent,1200\n".utf8).write(to: files[1])
            try Data("first draft\n".utf8).write(to: files[2])
        } catch {
            return log("debug shelf: fixtures failed: \(error)")
        }
        // An image as an app would put it on the pasteboard (TIFF), through the same adapter a drop goes through.
        let tiff = NSPasteboardItem()
        tiff.setData(sampleImage().tiffRepresentation ?? Data(), forType: .tiff)
        let drops = files.map(ShelfDrop.file) + [
            .text("Call the venue about Friday\nThey close at 6"),
            .link(URL(string: "https://example.com/shelf/notes")!),
        ] + [ShelfDrop.read(tiff)].compactMap { $0 }
        app.shelf.add(drops, from: "debug fixtures") { _ in
            try? FileManager.default.removeItem(at: files[2])   // the fixture copy only: now it's missing
            log("debug shelf: deleted fixture \(files[2].lastPathComponent)")
            app.shelf.show()
            whenChecked(app) {
                logItems(app, "fixtures")
                let panel = app.shelf.panel
                log("debug shelf: window floating \(panel?.level == .floating), all Spaces "
                    + "\(panel?.collectionBehavior.contains(.canJoinAllSpaces) == true), non-activating "
                    + "\(panel?.styleMask.contains(.nonactivatingPanel) == true), Nookshaw active \(NSApp.isActive), "
                    + "key \(panel?.isKeyWindow == true)")
                DebugHooks.whenPicturesSettle {
                    DebugHooks.save("shelf", { try app.shelf.snapshot(to: $0) }, to: snapshot)
                }
            }
        }
    }

    private static func sampleImage() -> NSImage {
        NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 35)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 40, y: 26, width: 14, height: 14)).fill()
            return true
        }
    }

    static func menu(_ app: AppController) {
        let menu = app.statusMenu!
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            log("debug shelf: menu \(menu.describeMenu())")
            menu.performItem(titled: "Drop Shelf")
            whenChecked(app) {
                log("debug shelf: after Drop Shelf: shown \(app.shelf.isShown), item ticked "
                    + "\(menu.item(titled: "Drop Shelf")?.state == .on)")
                menu.performItem(titled: "Drop Shelf")
                log("debug shelf: after Drop Shelf again: shown \(app.shelf.isShown)")
            }
        }
    }

    static func act(_ actions: [String], _ app: AppController) {
        guard let action = actions.first else { return }
        let shelf = app.shelf!
        let parts = action.split(separator: ":").map(String.init)
        let item = parts.count > 1 ? Int(parts[1]).flatMap { shelf.entries.indices.contains($0) ? shelf.entries[$0] : nil }
                                   : nil
        switch parts[0] {
        case "click": item.map { shelf.click($0.id, modifiers: []) }
        case "cmd": item.map { shelf.click($0.id, modifiers: .command) }
        case "shift": item.map { shelf.click($0.id, modifiers: .shift) }
        case "all": shelf.selectAll()
        case "remove": shelf.removeSelected()
        case "clear": shelf.confirmingClear = true
        case "cancel": shelf.confirmingClear = false
        case "confirm": shelf.clear()
        default: log("debug shelf: unknown action \(action)")
        }
        // Remove and Clear finish on the shelf's queue.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            logSelection(app, action)
            act(Array(actions.dropFirst()), app)
        }
    }

    static func addResult(_ target: String, _ app: AppController) {
        func run(_ url: URL) {
            let menu = ResultMenu.make(url: url, openTitle: "Open", onOpen: {})
            guard let item = menu.items.first(where: { $0.title == "Add to Shelf" }), let action = item.action else {
                return log("debug shelf: no Add to Shelf in the result menu (" + menu.items.map(\.title).joined(separator: " | ") + ")")
            }
            log("debug shelf: result menu " + menu.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | "))
            NSApp.sendAction(action, to: item.target, from: item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                app.shelf.show()
                whenChecked(app) { logItems(app, "after Add to Shelf on \(url.lastPathComponent)") }
            }
        }
        guard target == "YES" else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                run(URL(fileURLWithPath: (target as NSString).expandingTildeInPath))
            }
        }
        DebugHooks.waitUntil({ !app.panel.rows.isEmpty }, deadline: Date() + 60) {
            guard let row = app.panel.rows.first else { return log("debug shelf: the query found nothing to add") }
            run(row.url)
        }
    }

    static func statusDrop(_ urls: [URL], _ app: AppController) {
        guard let button = app.statusMenu.button,
              let view = button.subviews.lazy.compactMap({ $0 as? ShelfStatusDropView }).first else {
            return log("debug shelf: no drop view on the menubar icon")
        }
        let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
        let hit = button.superview.flatMap { $0.hitTest(center) }
        log("debug shelf: icon drop view types \(view.registeredDraggedTypes.map(\.rawValue).sorted()), a click "
            + "reaches \(hit === button ? "the button" : hit.map { "\(type(of: $0))" } ?? "nothing"), "
            + "menu \(app.statusMenu.describeMenu().isEmpty ? "missing" : "intact"), tooltip \(button.toolTip ?? "none")")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.spb722.Nookshaw.debug.shelf"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        log("debug shelf: icon drop taken \(view.take(pasteboard))")
        whenChecked(app) { logItems(app, "after icon drop") }
    }

    /// A search result dragged onto the shelf, then a shelf item dragged back onto it, through the shelf's real drop
    /// view; `DebugDragInfo` stands in for AppKit and asks the source what it offers each time, as a drag does.
    static func internalDrop(_ url: URL, _ app: AppController) {
        guard let drop = app.shelf.panel?.contentView as? ShelfDropView else { return log("debug shelf: no drop view") }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.spb722.Nookshaw.debug.shelf.internal"))
        defer { pasteboard.releaseGlobally() }
        func attempt(_ name: String, source: NSDraggingSource) {
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
            let info = DebugDragInfo(source: source, pasteboard: pasteboard)
            let before = info.draggingSourceOperationMask
            let entered = drop.draggingEntered(info)
            let over = info.draggingSourceOperationMask
            let taken = !entered.isEmpty && drop.performDragOperation(info)
            drop.draggingEnded(info)
            log("debug shelf: \(name): source offers \(describe(before)) inside Nookshaw, \(describe(over)) over the "
                + "shelf, \(describe(info.draggingSourceOperationMask)) after; shelf answers \(describe(entered)), "
                + "taken \(taken)")
        }
        let result = FileDragView()
        result.url = url
        attempt("search result drag", source: result)
        attempt("shelf item drag", source: ShelfDragView())
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { logItems(app, "after internal drops") }
    }

    private static func describe(_ operation: NSDragOperation) -> String {
        let names: [(NSDragOperation, String)] = [(.copy, "copy"), (.link, "link"), (.generic, "generic"),
                                                  (.private, "private"), (.move, "move"), (.delete, "delete")]
        let found = names.filter { operation.contains($0.0) }.map(\.1)
        return found.isEmpty ? "nothing" : found.joined(separator: "+")
    }

    /// Renames the first file behind the shelf's back, then writes what dragging every item out carries to a private
    /// pasteboard and reads it back as a drop target would (that's when the saved text and image are read).
    static func dragOut(_ app: AppController) {
        let shelf = app.shelf!
        if let file = shelf.entries.first(where: { $0.item.kind == .file && !$0.isMissing }), let path = file.item.path {
            let renamed = URL(fileURLWithPath: path).deletingLastPathComponent()
                .appendingPathComponent("Renamed " + (path as NSString).lastPathComponent)
            do {
                try FileManager.default.moveItem(at: URL(fileURLWithPath: path), to: renamed)
                log("debug shelf: renamed \((path as NSString).lastPathComponent) to \(renamed.lastPathComponent); the "
                    + "shelf still says \(file.title)")
            } catch {
                log("debug shelf: rename failed: \(error)")
            }
        }
        let started = Date()
        let items = shelf.draggable.compactMap(\.dragItem)
        let built = Int(Date().timeIntervalSince(started) * 1000)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.spb722.Nookshaw.debug.shelf.dragout"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        log("debug shelf: drag out built \(items.count) items in \(built) ms, written \(pasteboard.writeObjects(items.map(\.writer)))")
        for (index, item) in (pasteboard.pasteboardItems ?? []).enumerated() {
            let file = item.string(forType: .fileURL).flatMap(URL.init(string:))?.lastPathComponent ?? "none"
            let text = item.string(forType: .string).map { "\($0.count) characters" } ?? "none"
            let images = item.types.filter { [.png, .tiff, ShelfDrop.jpeg, ShelfDrop.heic].contains($0) }
                .map { "\($0.rawValue) \(item.data(forType: $0)?.count ?? 0) bytes" }
            log("debug shelf: drag out item \(index): file \(file), text \(text), link "
                + "\(item.string(forType: .URL) ?? "none"), images [\(images.joined(separator: ", "))]")
        }
    }
}

/// Just enough of a drag for `internalDrop`: the source and pasteboard, and the source's offer inside Nookshaw asked
/// afresh each time, as AppKit asks it.
private final class DebugDragInfo: NSObject, NSDraggingInfo {
    let source: NSDraggingSource
    let draggingPasteboard: NSPasteboard
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(source: NSDraggingSource, pasteboard: NSPasteboard) {
        self.source = source
        draggingPasteboard = pasteboard
    }

    var draggingSource: Any? { source }
    /// Both `FileDragView` and `ShelfDragView` answer their session with `DragOut.mask`; a session can't be made here.
    var draggingSourceOperationMask: NSDragOperation { DragOut.mask(for: .withinApplication) }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

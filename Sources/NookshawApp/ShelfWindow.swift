import AppKit
import SwiftUI

/// The shelf's window: a small floating panel on every Space and beside full-screen apps that never takes the keyboard
/// from the app you're in. Closing it only hides it; the items stay.
final class ShelfWindowController: NSObject, NSWindowDelegate {
    let panel: NSPanel
    private unowned let shelf: ShelfController
    /// The frame is saved in Nookshaw's own settings (not the window's autosave, which always writes the standard
    /// defaults), so `-defaultsSuite` runs never move the real shelf.
    private static let frameKey = "shelfFrame"

    init(shelf: ShelfController) {
        self.shelf = shelf
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        super.init()
        // The name Mission Control, the Window menu and VoiceOver use; the title bar shows the view's "Shelf · n".
        panel.title = "Drop Shelf"
        panel.applyNookTitledChrome()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 220, height: 220)
        panel.delegate = self
        let content = ShelfDropView(onDrop: { [weak shelf] drops in shelf?.add(drops, from: "drop") })
        let hosting = NSHostingView(rootView: ShelfView(shelf: shelf))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: content.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
        if let saved = AppSettings.defaults.string(forKey: Self.frameKey) {
            panel.setFrame(from: saved)
        } else if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - 24))
        }
    }

    /// In front, without activating Nookshaw.
    func show() {
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        shelf.hide()
        return false
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard panel.isVisible else { return }
        AppSettings.defaults.set(panel.frameDescriptor, forKey: Self.frameKey)
    }
}

/// Takes drops of files, links, images and text for whatever it's under (the shelf's content, the menubar icon).
/// Drags of the shelf's own items are refused, so dropping an item back on the shelf does nothing. Search results and
/// clipboard items dragged from Nookshaw's other windows are taken as copies: while one hovers here, `DragOut.overShelf`
/// lets their source offer a copy inside the app, which it offers nowhere else in Nookshaw.
class ShelfDropView: NSView {
    let onDrop: ([ShelfDrop]) -> Void
    /// Called with true while a drag that can drop hovers, false when it leaves or drops.
    var onHover: (Bool) -> Void = { _ in }

    init(onDrop: @escaping ([ShelfDrop]) -> Void) {
        self.onDrop = onDrop
        super.init(frame: .zero)
        registerForDraggedTypes(ShelfDrop.types)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Only looks at the types: reading (and converting) the pasteboard waits for the drop.
    private func accepts(_ info: NSDraggingInfo) -> Bool {
        !(info.draggingSource is ShelfDragView) && info.draggingPasteboard.availableType(from: ShelfDrop.types) != nil
    }

    /// A copy when it can drop here. A drag from Nookshaw is marked as over the shelf, so its source offers the copy.
    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        let ok = accepts(info)
        DragOut.overShelf = ok && info.draggingSource != nil
        return ok ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = operation(sender)
        onHover(!operation.isEmpty)
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        operation(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        DragOut.overShelf = false
        onHover(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        DragOut.overShelf = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        DragOut.overShelf = false
        onHover(false)
        guard accepts(sender) else { return false }
        return take(sender.draggingPasteboard)
    }

    /// Adds what `pasteboard` holds; false (the drop refused) when none of it is a file, link, image or text.
    @discardableResult
    func take(_ pasteboard: NSPasteboard) -> Bool {
        let drops = ShelfDrop.read(pasteboard)
        guard !drops.isEmpty else { return false }
        onDrop(drops)
        return true
    }
}

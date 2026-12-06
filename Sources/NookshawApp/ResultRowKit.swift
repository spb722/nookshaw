import AppKit
import NookshawKit
import SwiftUI

/// A result as a row: thumbnail (or a document's text tile), name with the page or moment, and the matched words (or
/// where it is, "files › screenshots"). The search panel's list shows these; other windows with results (meeting
/// prep…) can too.
struct ResultRowView: View {
    let row: ResultRow
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            // Code's thumbnail would be a page of tiny text: its file type's icon says more.
            ThumbnailView(url: row.url, side: 36, width: 48, iconOnly: row.kind == .code, row: row)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Self.selectedTitle : Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let place = row.place { NookTag(place, style: selected ? .accent : .neutral) }
                }
                if let excerpt = row.excerpt, row.matchedWords, row.kind != .code {
                    Text(highlighted(excerpt, size: 13))
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Self.selectedDetail : Theme.textSecondary)
                        .lineLimit(1)
                } else {
                    Text(row.location)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Self.selectedDetail : Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.url.path)
                        .accessibilityValue(row.url.path)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .selectableRow(isSelected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.kind.title), \(row.name), in \(row.location), \(row.reason)")
    }
    private static let selectedTitle = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[900], dark: Palette.neutral[100]), name: "resultSelectedTitle"))
    private static let selectedDetail = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[800], dark: Palette.terracotta[200]), name: "resultSelectedDetail"))
}

extension LocationLabel {
    /// Where a result is: its breadcrumb inside the searched folder, the full path as the tooltip.
    init(_ row: ResultRow, showsIcon: Bool = true, reveal: Bool = false) {
        if let root = row.root {
            self.init(path: row.id, root: root, showsIcon: showsIcon, reveal: reveal)
        } else {
            self.init(path: row.url.deletingLastPathComponent().path, showsIcon: showsIcon, reveal: reveal)
        }
    }
}

/// A document without a picture, as its type and first lines (`TextTile`) from text the index already has. Below
/// `TextTile`'s own size (a row's thumbnail) it's drawn at that size and scaled down, so it reads as the same tile.
struct ResultTextTile: View {
    let row: ResultRow
    /// A fixed box to scale the tile into; nil fills what it's given.
    var size: CGSize?
    @State private var text: String?

    private static let natural: CGFloat = 132

    var body: some View {
        Group {
            if let size {
                let scale = min(1, min(size.width, size.height) / Self.natural)
                tile
                    .frame(width: size.width / scale, height: size.height / scale)
                    .scaleEffect(scale)
                    .frame(width: size.width, height: size.height)
            } else {
                tile
            }
        }
        .task(id: row.previewKey) {
            text = Thumbnails.shared.cachedExcerpt(row)
            if text == nil { text = await Thumbnails.shared.excerpt(row) }
        }
    }

    private var tile: some View {
        TextTile(typeLabel: row.url.pathExtension.isEmpty ? row.kind.title : row.url.pathExtension,
                 text: text ?? "", icon: row.kind.icon)
    }
}

/// The right-click menu of a result: Open, Show in Finder, Copy, Copy Path, then any extra actions.
enum ResultMenu {
    /// Actions every result menu offers after its own (a feature adds "Add to Shelf" here once, at launch, and the
    /// panel, the window and every other result list get it). Called each time a menu opens; return [] to skip.
    @MainActor static var extraActions: [(URL) -> [NSMenuItem]] = []

    @MainActor static func make(url: URL, openTitle: String, onOpen: @escaping () -> Void,
                                extra: [NSMenuItem] = []) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(openTitle) { onOpen() })
        menu.addItem(ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
        })
        menu.addItem(ActionMenuItem("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        })
        let more = extra + extraActions.flatMap { $0(url) }
        if !more.isEmpty {
            menu.addItem(.separator())
            more.forEach(menu.addItem)
        }
        return menu
    }
}

/// Dragging things out of Nookshaw, always as a copy.
enum DragOut {
    /// One thing to drag: what goes on the pasteboard (a file's `NSURL`, an `NSPasteboardItem` with text and a
    /// file…) and the picture under the pointer.
    struct Item {
        let writer: NSPasteboardWriting
        let image: NSImage

        /// A file, shown by its thumbnail if one is cached, else its icon.
        static func file(_ url: URL) -> Item {
            Item(writer: url as NSURL,
                 image: Thumbnails.shared.cached(url, side: ThumbnailView.side) ?? NSWorkspace.shared.icon(forFile: url.path))
        }
    }

    /// How far (in points, squared) the mouse moves before a press becomes a drag.
    static let threshold: CGFloat = 9

    /// Whether the mouse has gone from `down` to `event` far enough to start a drag.
    static func moved(from down: NSEvent, to event: NSEvent) -> Bool {
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        return dx * dx + dy * dy > threshold
    }

    /// Starts a drag of `items` from `view`, pictured under where the mouse went down (each one a little further
    /// along, so several show as a stack). The source answers `draggingSession(_:sourceOperationMaskFor:)` with
    /// `mask(for:)`.
    @MainActor @discardableResult
    static func begin(_ items: [Item], from view: NSView, event down: NSEvent,
                      source: NSDraggingSource) -> NSDraggingSession? {
        guard !items.isEmpty else { return nil }
        overShelf = false
        let point = view.convert(down.locationInWindow, from: nil)
        let side: CGFloat = 44
        let dragging = items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.writer)
            let offset = CGFloat(index) * 4
            draggingItem.setDraggingFrame(NSRect(x: point.x - side / 2 + offset, y: point.y - side / 2 - offset,
                                                 width: side, height: side),
                                          contents: item.image)
            return draggingItem
        }
        return view.beginDraggingSession(with: dragging, event: down, source: source)
    }

    /// Set by the shelf while one of these drags hovers over it: the one place inside Nookshaw a drag may be dropped.
    @MainActor static var overShelf = false

    /// Copy, never move: dropping a result into a Finder folder must not take it away from where it lives. Inside
    /// Nookshaw only the shelf takes a drop (as a copy); anywhere else, such as the search field, there's nowhere to drop.
    @MainActor static func mask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : overShelf ? .copy : []
    }
}

/// Click to select, double-click to open, drag to copy the file into Finder, Mail, a chat… (an AppKit dragging
/// source, `FileDragView`).
struct FileDragArea: NSViewRepresentable {
    let url: URL
    /// "Open at 0:06": what double-click and the menu's first item do.
    var openTitle = "Open"
    let onClick: () -> Void
    let onOpen: () -> Void
    /// More right-click actions for this list's results, after the usual ones (and before `ResultMenu.extraActions`).
    var extraActions: (URL) -> [NSMenuItem] = { _ in [] }

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.url = url
        view.openTitle = openTitle
        view.onClick = onClick
        view.onOpen = onOpen
        view.extraActions = extraActions
        // The area covers the row, so the full path's tooltip is the area's (the breadcrumb's own sits under it).
        view.toolTip = url.path
    }
}

final class FileDragView: NSView, NSDraggingSource {
    var url: URL?
    var openTitle = "Open"
    var onClick: () -> Void = {}
    var onOpen: () -> Void = {}
    var extraActions: (URL) -> [NSMenuItem] = { _ in [] }
    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            mouseDownEvent = nil
            onOpen()
        } else {
            mouseDownEvent = event
            onClick()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, let url, DragOut.moved(from: down, to: event) else { return }
        mouseDownEvent = nil
        DragOut.begin([.file(url)], from: self, event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
    }

    /// Right-click: select it, and offer what you'd do with a file.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let url else { return nil }
        onClick()
        return ResultMenu.make(url: url, openTitle: openTitle, onOpen: onOpen, extra: extraActions(url))
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        DragOut.mask(for: context)
    }
}

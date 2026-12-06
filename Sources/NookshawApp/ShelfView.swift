import AppKit
import NookshawKit
import SwiftUI
import UniformTypeIdentifiers

/// The shelf's content: Select All, Remove and Clear at the top, the items as rounded tiles, Drag All n Out at the
/// bottom. The "Shelf · n" header is drawn in the title bar (the window keeps its "Drop Shelf" title for Mission
/// Control and VoiceOver). Every action is a click or a drag, so it works with the mouse alone.
struct ShelfView: View {
    let shelf: ShelfController
    /// The title bar's height, to draw the header in it.
    @State private var titleBar: CGFloat = 0

    private var counts: ShelfCounts {
        ShelfCounts(total: shelf.entries.count, missing: shelf.entries.count - shelf.draggable.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if shelf.entries.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8, alignment: .top)], spacing: 14) {
                        ForEach(shelf.entries) { entry in
                            ShelfTile(entry: entry, selected: shelf.selection.contains(entry.id))
                                .overlay(ShelfDragArea(drag: { shelf.dragged(from: entry.id) },
                                                       onClick: { shelf.click(entry.id, modifiers: $0) },
                                                       onOpen: { open(entry) },
                                                       menu: { shelf.itemMenu(entry) },
                                                       help: entry.detail))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 18)
                }
            }
            if let message = shelf.message {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }
            Group { if shelf.confirmingClear { confirmClear } else { footer } }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Theme.surface)
        }
        .frame(minWidth: 220, minHeight: 220)
        .overlay(alignment: .top) { header }
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.safeAreaInsets.top, initial: true) { titleBar = proxy.safeAreaInsets.top }
        })
        .nookWindow()
    }

    /// "Shelf · 6", centred in the title bar above the content.
    private var header: some View {
        Text(counts.header)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .padding(.horizontal, 60)
            .frame(maxWidth: .infinity)
            .frame(height: titleBar)
            .offset(y: -titleBar)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isHeader)
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button("Select All") { shelf.selectAll() }
                .buttonStyle(.nook(.ghost, size: .small))
                .disabled(shelf.entries.isEmpty)
            Spacer()
            NookIconButton(.circleMinus, label: "Remove the selected items from the shelf (your files stay where they are)",
                           size: .small) { shelf.removeSelected() }
                .disabled(shelf.selection.isEmpty)
            NookIconButton(.trash2, label: "Clear Shelf", size: .small) { shelf.confirmingClear = true }
                .disabled(shelf.entries.isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private var empty: some View {
        NookEmptyState(icon: .inbox, title: "Nothing here yet", message: "Drop files, text, images or links here")
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Not a button (there is nothing to press): a pill drawn like the primary button whose whole area is a drag source
    /// for every item that isn't missing.
    private var footer: some View {
        let counts = counts
        return Label { Text(counts.dragOutTitle) } icon: { Image(nook: .layers).nookIcon(size: 14) }
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .background(Pill().fill(Theme.accentFill))
            .opacity(counts.dragOutCount == 0 ? 0.45 : 1)
            .overlay(ShelfDragArea(drag: { shelf.draggable }, help: "Drag every item that isn't missing"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(counts.dragOutTitle)
            .accessibilityHint("Drag to move all items out")
    }

    private var confirmClear: some View {
        HStack(spacing: 8) {
            Text("Clear all \(shelf.entries.count) items?")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer()
            Button("Cancel") { shelf.confirmingClear = false }
                .buttonStyle(.nook(.ghost, size: .small))
            Button("Clear Shelf", role: .destructive) { shelf.clear() }
                .buttonStyle(.nook(.destructive, size: .small))
        }
    }

    private func open(_ entry: ShelfEntry) {
        guard let url = entry.openURL else { return }
        NSWorkspace.shared.open(url)
    }
}

/// An item: a rounded tile with its picture or kind icon, and its name (a text's first line, a link's host). When its
/// file is gone, a dashed outline labeled "Missing" instead of a dimmed or broken picture.
private struct ShelfTile: View {
    let entry: ShelfEntry
    let selected: Bool
    private static let side: CGFloat = 64
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous) }

    var body: some View {
        VStack(spacing: 6) {
            picture
                .frame(width: Self.side, height: Self.side)
            Text(entry.title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(maxWidth: 88)
            if entry.isMissing {
                NookTag("Missing", style: .accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .background(SelectableRowBackground(isSelected: selected, cornerRadius: Theme.Radius.md))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), \(entry.isMissing ? "missing" : entry.detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        if entry.isMissing {
            Image(nook: .fileX)
                .nookIcon(size: 26)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: Self.side, height: Self.side)
                .overlay(shape.strokeBorder(Theme.textSecondary.opacity(0.6),
                                            style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
        } else {
            switch entry.item.kind {
            case .link:
                kindIcon(.link)
            case .text:
                kindIcon(.fileText)
            default:
                if let url = entry.fileURL, let icon = Self.plainIcon(url) {
                    // A blank page tells nothing: plain text and tables get their kind's icon.
                    kindIcon(icon)
                } else if let url = entry.fileURL {
                    ThumbnailView(url: url, side: Self.side)
                        .clipShape(shape)
                        .nookShadow(.sm)
                } else {
                    kindIcon(.file)
                }
            }
        }
    }

    private static func plainIcon(_ url: URL) -> NookIcon? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .delimitedText) { return .sheet }
        return type.conforms(to: .plainText) ? .fileText : nil
    }

    private func kindIcon(_ icon: NookIcon) -> some View {
        Image(nook: icon)
            .nookIcon(size: 26)
            .foregroundStyle(Theme.text)
            .frame(width: Self.side, height: Self.side)
            .background(shape.fill(Theme.surface))
    }
}

/// Click to select (Command and Shift add to it), double-click to open, drag to copy out, right-click for the item's
/// menu. AppKit, as the search results' `FileDragView` is, for a real dragging session.
struct ShelfDragArea: NSViewRepresentable {
    /// What a drag from here carries.
    let drag: () -> [ShelfEntry]
    var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
    var onOpen: () -> Void = {}
    var menu: () -> NSMenu? = { nil }
    /// The tooltip (this view is on top, so a SwiftUI `.help` underneath never shows).
    var help: String?

    func makeNSView(context: Context) -> ShelfDragView { ShelfDragView() }

    func updateNSView(_ view: ShelfDragView, context: Context) {
        view.drag = drag
        view.onClick = onClick
        view.onOpen = onOpen
        view.makeMenu = menu
        view.toolTip = help
    }
}

final class ShelfDragView: NSView, NSDraggingSource {
    var drag: () -> [ShelfEntry] = { [] }
    var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
    var onOpen: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }
    private var mouseDownEvent: NSEvent?

    // The shelf never becomes key on its own: the first click must already count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            // Control-click is a right-click: the item's menu, not a selection change.
            mouseDownEvent = nil
            if let menu = makeMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
        } else if event.clickCount == 2 {
            mouseDownEvent = nil
            onOpen()
        } else {
            mouseDownEvent = event
            onClick(event.modifierFlags)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, DragOut.moved(from: down, to: event) else { return }
        mouseDownEvent = nil
        let items = drag().compactMap(\.dragItem)
        guard !items.isEmpty else { return }
        log("shelf: dragging \(items.count) out")
        DragOut.begin(items, from: self, event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        DragOut.mask(for: context)
    }

    // The items stay on the shelf whatever the drop did, so the same set can go to several places.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        log("shelf: drag ended (\(operation.isEmpty ? "not dropped" : "copied"))")
    }
}

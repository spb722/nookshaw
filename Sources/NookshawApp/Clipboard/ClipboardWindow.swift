import AppKit
import NookshawKit
import SwiftUI

/// The clipboard window: a floating panel that never activates Nookshaw, so the app you came from stays in front and
/// Paste lands there. It shows on the screen with the pointer and closes when you click elsewhere (not while you
/// drag an item out of it, or while it asks something).
final class ClipboardWindowController: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 420, height: 560)

    private unowned let clipboard: ClipboardController
    private var panel: ClipboardPanel?
    private var keyMonitor: Any?
    /// A drag out of the window is under way: it stays open until it ends.
    var dragging = false
    /// Shown and not closed since (offscreen runs never order the panel front, so this isn't `isVisible`).
    private(set) var isShown = false

    init(clipboard: ClipboardController) {
        self.clipboard = clipboard
    }

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        isShown = true
        let panel = self.panel ?? makePanel()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: area.midY - Self.size.height / 2 + area.height * 0.06,
                              width: Self.size.width, height: Self.size.height), display: true)
        guard !AppController.offscreen else { return }
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func close() {
        isShown = false
        guard let panel else { return }
        removeKeyMonitor()
        if panel.isVisible { panel.orderOut(nil) }
        clipboard.dismissHint()
        clipboard.forgetThumbnails()
        clipboard.app.windowClosed()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(panel, to: url, cornerRadius: Theme.Radius.lg)
    }

    var window: NSWindow? { panel }

    private func makePanel() -> ClipboardPanel {
        let panel = ClipboardPanel()
        panel.delegate = self
        let hosting = NSHostingView(rootView: ClipboardView(clipboard: clipboard))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, !dragging, panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        close()
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === panel else { return event }
            return handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// ↑/↓ move, ⏎ pastes (copies without Accessibility), ⌘C copies, ⌘P pins, ⌘⌫ deletes, Esc closes. A plain ⌫ is
    /// always the search field's: holding it to clear the query must never go on to delete items, and a held ⌘⌫ deletes
    /// one item only. True when the key was used.
    func handle(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        let fieldSelection = (panel?.firstResponder as? NSTextView)?.selectedRange().length ?? 0
        switch event.keyCode {
        case 125: clipboard.moveSelection(1)
        case 126: clipboard.moveSelection(-1)
        case 53:
            if clipboard.hint != nil { clipboard.dismissHint() } else { close() }
        case 36, 76:
            guard let clip = clipboard.selected else { return false }
            clipboard.paste(clip)
        case 51 where command:
            guard !event.isARepeat else { return true }
            guard let clip = clipboard.selected else { return false }
            clipboard.delete(clip)
        default:
            guard command, let key = event.charactersIgnoringModifiers?.lowercased(), let clip = clipboard.selected
            else { return false }
            switch key {
            case "c" where fieldSelection == 0:
                if clipboard.copy(clip) { clipboard.flash("Copied") }
            case "p":
                clipboard.setPinned(clip, !clip.pinned)
            default:
                return false
            }
        }
        return true
    }
}

/// Floating, and key without making Nookshaw the active app (you type into its search field).
final class ClipboardPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: ClipboardWindowController.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                   defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        applyNookBorderlessChrome()
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        title = "Clipboard History"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: The view

struct ClipboardView: View {
    @Bindable var clipboard: ClipboardController
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            PillField("Search clipboard history", text: $clipboard.query, icon: .clipboard, size: .medium, onSubmit: {}) {
                if clipboard.isPaused || !clipboard.settings.enabled {
                    NookTag(clipboard.settings.enabled ? "Paused" : "Off")
                        .help("Recording is \(clipboard.settings.enabled ? "paused" : "off"): new copies aren't saved")
                }
            }
            .focused($fieldFocused)
            .padding(Theme.space(3))
            list
            if let hint = clipboard.hint {
                HintBar(hint: hint, clipboard: clipboard)
                    .padding(Theme.space(3))
            }
            // The mock's footer has the hints on the left and Clear History… on the right, 16 points in from each edge;
            // KeyHintFooter puts its hints on the right, so this row draws them itself.
            HStack(spacing: Theme.space(3)) {
                ForEach([KeyHint(["↩"], "Paste"), KeyHint(["⌘C"], "Copy"), KeyHint(["⌘P"], "Pin")], id: \.self) { hint in
                    HStack(spacing: 6) {
                        Keycaps(caps: hint.keys, size: 11)
                        Text(hint.label).lineLimit(1).fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(Keycaps.spoken(hint.keys)), \(hint.label)")
                }
                Spacer(minLength: Theme.space(2))
                Button("Clear History…") { clipboard.confirmClearHistory(in: clipboard.window.window) }
                    .buttonStyle(.nook(.ghost, size: .small))
                    .disabled(clipboard.items.isEmpty && clipboard.query.isEmpty)
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Theme.surface)
        }
        .frame(width: ClipboardWindowController.size.width, height: ClipboardWindowController.size.height)
        .nookWindow(.panel)
        .ignoresSafeArea()
        .onAppear { fieldFocused = true }
    }

    @ViewBuilder private var list: some View {
        let searching = !clipboard.query.trimmingCharacters(in: .whitespaces).isEmpty
        if clipboard.isLoaded && clipboard.items.isEmpty {
            VStack {
                Spacer()
                NookEmptyState(icon: .clipboard,
                               title: searching ? "No matching copies" : "Nothing copied yet",
                               message: searching ? "Nothing in your clipboard history matches."
                                   : clipboard.isRecording ? "What you copy shows up here, newest first."
                                   : "Recording is \(clipboard.settings.enabled ? "paused" : "off").")
                Spacer()
            }
            .padding(Theme.space(3))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if searching {
                            section("Matches", clipboard.items)
                        } else {
                            if !clipboard.pinned.isEmpty { section("Pinned", clipboard.pinned) }
                            section("Recent", clipboard.recent)
                        }
                    }
                    .padding(.horizontal, Theme.space(3))
                    .padding(.bottom, Theme.space(3))
                }
                .onChange(of: clipboard.selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ clips: [ClipRecord]) -> some View {
        if !clips.isEmpty {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
            ForEach(clips) { clip in
                ClipRowView(clip: clip, selected: clip.id == clipboard.selection, thumbnail: clipboard.thumbnail(clip))
                    .overlay(ClipDragArea(clip: clip, clipboard: clipboard))
                    .id(clip.id)
            }
        }
    }
}

private struct HintBar: View {
    let hint: ClipboardController.Hint
    let clipboard: ClipboardController

    var body: some View {
        HStack(spacing: Theme.space(2)) {
            switch hint {
            case .pastePermission:
                Image(nook: .hand)
                    .nookIcon(size: 18)
                    .foregroundStyle(Theme.accentText)
                    .accessibilityHidden(true)
                Text("**Copied.** To paste for you, Nookshaw needs Accessibility access.")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Allow…") { clipboard.openPrivacySettings() }
                    .buttonStyle(.nook(.secondary))
                    .fixedSize()
                    .help("Open Accessibility in System Settings to allow pasting into the app in front")
            case .note(let text):
                Text(text).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Spacer()
            }
        }
        .padding(Theme.space(3))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            .fill(hint == .pastePermission ? Self.permissionFill : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            .strokeBorder(hint == .pastePermission ? Self.permissionBorder : .clear, lineWidth: 1))
    }
    private static let permissionFill = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[100], dark: Palette.terracotta[400].opacity(0.12)),
        name: "pastePermissionFill"))
    private static let permissionBorder = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[300], dark: Palette.terracotta[400].opacity(0.45)),
        name: "pastePermissionBorder"))
}

/// One item: its kind's picture (the image's thumbnail, the file's icon), a preview, where it came from and when.
struct ClipRowView: View {
    let clip: ClipRecord
    let selected: Bool
    let thumbnail: NSImage?

    var body: some View {
        let missing = ClipboardController.isMissing(clip)
        HStack(spacing: 10) {
            icon
                .frame(width: 40, height: 40)
                .opacity(missing ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 15, weight: clip.kind == .text ? .regular : .semibold))
                        .foregroundStyle(selected ? Self.selectedTitle : Theme.text)
                        .lineLimit(clip.kind == .text ? 2 : 1)
                        .truncationMode(clip.kind == .files ? .middle : .tail)
                    if clip.pinned {
                        Image(nook: .pin).nookIcon(size: 10).foregroundStyle(Theme.accentText)
                            .accessibilityHidden(true)
                    }
                }
                Text(detail(missing: missing))
                    .font(.system(size: 12))
                    .foregroundStyle(missing ? Theme.danger : selected ? Self.selectedDetail : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .selectableRow(isSelected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(clip.kind.rawValue), \(title), \(detail(missing: missing))")
        .accessibilityValue(clip.kind == .link ? clip.url?.absoluteString ?? "" : "")
        .help(clip.url?.absoluteString ?? title)
    }

    @ViewBuilder private var icon: some View {
        switch clip.kind {
        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            } else {
                symbol(.image)
            }
        case .files:
            if let first = clip.files.first, FileManager.default.fileExists(atPath: first.path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: first.path)).resizable()
            } else {
                symbol(.fileX)
            }
        case .link: symbol(.link)
        case .text: symbol(.text)
        }
    }

    private func symbol(_ icon: NookIcon) -> some View {
        Image(nook: icon)
            .nookIcon(size: 16)
            .foregroundStyle(selected ? Self.selectedTitle : Theme.textSecondary)
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                .fill(selected ? Self.selectedTile : Self.tile))
    }

    private static let selectedTitle = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[900], dark: Palette.neutral[100]), name: "clipSelectedTitle"))
    private static let selectedDetail = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[800], dark: Palette.terracotta[200]), name: "clipSelectedDetail"))
    /// The mock's sand tile in light (`surfaceRaised` is cream there); neutral-800 in dark, as `surfaceRaised`.
    private static let tile = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.surface, dark: Palette.neutral[800]), name: "clipTile"))
    private static let selectedTile = Color(nsColor: Theme.NS.dynamic(
        Palette.Pair(light: Palette.terracotta[300], dark: Palette.terracotta[700]), name: "clipSelectedTile"))

    private var title: String {
        switch clip.kind {
        case .text:
            return (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isNewline).prefix(2).joined(separator: "\n")
        case .link: return clip.url?.host() ?? clip.url?.absoluteString ?? "Link"
        case .image: return clip.imagePath.map { ($0 as NSString).lastPathComponent } ?? "Image"
        case .files:
            let names = clip.files.map(\.lastPathComponent)
            return names.count == 1 ? names[0] : "\(names[0]) and \(names.count - 1) more"
        }
    }

    private func detail(missing: Bool) -> String {
        var parts: [String] = []
        if missing { parts.append(clip.files.count == 1 ? "File is missing" : "Files are missing") }
        if clip.kind == .link, let url = clip.url {
            parts.append((url.host() ?? "") + (url.path == "/" ? "" : url.path))
        }
        if let source = clip.sourceName { parts.append(source) }
        parts.append(clip.lastCopied.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        return parts.joined(separator: " · ")
    }
}

// MARK: Clicks and drags

/// Click to select, double-click to paste, right-click for the actions, drag the item into another app (as a copy).
struct ClipDragArea: NSViewRepresentable {
    let clip: ClipRecord
    let clipboard: ClipboardController

    func makeNSView(context: Context) -> ClipDragView { ClipDragView() }

    func updateNSView(_ view: ClipDragView, context: Context) {
        view.clip = clip
        view.clipboard = clipboard
        // This view takes the row's mouse events, so the row's own `.help` never shows; the link's full URL goes here.
        view.toolTip = clip.kind == .link ? clip.url?.absoluteString : nil
    }
}

final class ClipDragView: NSView, NSDraggingSource {
    var clip: ClipRecord?
    weak var clipboard: ClipboardController?
    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let clip, let clipboard else { return }
        clipboard.selection = clip.id
        if event.clickCount == 2 {
            mouseDownEvent = nil
            clipboard.paste(clip)
        } else {
            mouseDownEvent = event
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, let clip, let clipboard, DragOut.moved(from: down, to: event) else { return }
        mouseDownEvent = nil
        let items = Self.dragItems(clip, thumbnail: clipboard.thumbnail(clip))
        guard !items.isEmpty else { return }   // a missing file: nothing to drag
        clipboard.window.dragging = true
        if DragOut.begin(items, from: self, event: down, source: self) == nil { clipboard.window.dragging = false }
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let clip, let clipboard else { return nil }
        clipboard.selection = clip.id
        return ClipMenu.make(clip, clipboard: clipboard)
    }

    /// What each kind puts on the drag pasteboard: text as text, a link as its URL, a picture as its PNG file (and
    /// the PNG, for apps that take image data), files as the files that are still there.
    static func dragItems(_ clip: ClipRecord, thumbnail: NSImage?) -> [DragOut.Item] {
        func symbol(_ name: String) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        }
        switch clip.kind {
        case .text:
            let item = NSPasteboardItem()
            item.setString(clip.text ?? "", forType: .string)
            return [DragOut.Item(writer: item, image: symbol("text.alignleft"))]
        case .link:
            guard let url = clip.url else { return [] }
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .URL)
            item.setString(url.absoluteString, forType: .string)
            return [DragOut.Item(writer: item, image: symbol("link"))]
        case .image:
            guard let path = clip.imagePath, FileManager.default.fileExists(atPath: path) else { return [] }
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
            if let png = FileManager.default.contents(atPath: path) { item.setData(png, forType: .png) }
            return [DragOut.Item(writer: item, image: thumbnail ?? NSWorkspace.shared.icon(forFile: path))]
        case .files:
            return ClipboardController.existingFiles(clip).map { url in
                DragOut.Item(writer: url as NSURL, image: NSWorkspace.shared.icon(forFile: url.path))
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        DragOut.mask(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        clipboard?.window.dragging = false
    }
}

/// An item's right-click menu.
enum ClipMenu {
    @MainActor static func make(_ clip: ClipRecord, clipboard: ClipboardController) -> NSMenu {
        let menu = NSMenu()
        let missing = ClipboardController.isMissing(clip)
        let paste = ActionMenuItem("Paste") { clipboard.paste(clip) }
        let copy = ActionMenuItem("Copy") { if clipboard.copy(clip) { clipboard.flash("Copied") } }
        paste.isEnabled = !missing
        copy.isEnabled = !missing
        menu.autoenablesItems = false
        menu.addItem(paste)
        menu.addItem(copy)
        if clip.kind == .files || clip.kind == .image, !missing {
            let urls = clip.kind == .files ? ClipboardController.existingFiles(clip)
                : clip.imagePath.map { [URL(fileURLWithPath: $0)] } ?? []
            menu.addItem(ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(clip.pinned ? "Unpin" : "Pin") { clipboard.setPinned(clip, !clip.pinned) })
        menu.addItem(ActionMenuItem("Delete") { clipboard.delete(clip) })
        let more = ClipboardController.extraActions.flatMap { $0(clip) }
        if !more.isEmpty {
            menu.addItem(.separator())
            more.forEach(menu.addItem)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Clear History…") { clipboard.confirmClearHistory(in: clipboard.window.window) })
        return menu
    }
}

import AppKit
import SwiftUI

/// The menubar icon: the nook mark (D7), an arch-topped alcove drawn in code in the menu bar's own text color. While the
/// model downloads or files index, it fills from the bottom as far as it has come, with a sliver at 0% so that is not
/// the idle outline; while indexing is paused, two bars stand inside it. The Windows and Linux tray draws the same states
/// from `Resources/AppIcon/tray*.png`.
enum StatusIcon {
    /// The alcove's outer edge in the 18-point canvas (y down): 14 × 17, its top fully round, 3-point bottom corners.
    private static let outline = CGRect(x: 2, y: 0.5, width: 14, height: 17)
    private static let line: CGFloat = 2

    /// `update`: a newer version is waiting, a terracotta dot at the top right. The dot can't be a template's single
    /// color, so then the image isn't a template and draws the mark itself in `appearance`'s label color (the status
    /// button's `effectiveAppearance`, or the drawing appearance at the time); the menu redraws it when that changes.
    static func image(progress: Double?, paused: Bool = false, update: Bool = false,
                      appearance: NSAppearance? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let drawing = appearance ?? NSAppearance.currentDrawing()
            let ink = update ? resolved(.labelColor, in: drawing) : NSColor.black
            context.setFillColor(ink.cgColor)
            context.setStrokeColor(ink.cgColor)
            context.addPath(NookMarkShape(bottomRadius: 3 - line / 2)
                .path(in: outline.insetBy(dx: line / 2, dy: line / 2)).cgPath)
            context.setLineWidth(line)
            context.strokePath()
            let inside = outline.insetBy(dx: line, dy: line)
            if paused {
                for x in [inside.minX + 2, inside.maxX - 4] {
                    context.fill(CGRect(x: x, y: inside.minY + 3, width: 2, height: inside.height - 5))
                }
            } else if let progress {
                context.saveGState()
                context.addPath(NookMarkShape(bottomRadius: 3 - line).path(in: inside).cgPath)
                context.clip()
                let height = max(1, inside.height * min(1, max(0, progress)))
                context.fill(CGRect(x: inside.minX, y: inside.maxY - height, width: inside.width, height: height))
                context.restoreGState()
            }
            if update {
                // Cut a gap around it, so it reads as a dot on the mark and not part of it.
                let dot = CGRect(x: 12.5, y: 0, width: 5.5, height: 5.5)
                context.setBlendMode(.clear)
                context.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
                context.setBlendMode(.normal)
                context.setFillColor(resolved(Theme.NS.accent, in: drawing).cgColor)
                context.fillEllipse(in: dot)
            }
            return true
        }
        image.isTemplate = !update
        image.accessibilityDescription = "Nookshaw"
        return image
    }

    /// A dynamic color's value in this appearance (a drawing handler can run under another appearance than the bar's).
    private static func resolved(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        var value = color
        appearance.performAsCurrentDrawingAppearance { value = color.usingColorSpace(.sRGB) ?? color }
        return value
    }
}

/// The menubar icon and its menu: what's going on (with a progress bar), Search…, the window, Pause, Settings, Quit.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var button: NSStatusBarButton? { statusItem.button }
    private let menu = NSMenu()
    var onSearch: () -> Void = {}
    var onOpenWindow: () -> Void = {}
    var onSettings: () -> Void = {}
    var onChooseFolders: () -> Void = {}
    var onPauseChanged: (Bool) -> Void = { _ in }
    var onCheckForUpdates: () -> Void = {}
    /// Features' items, after Open Nookshaw, by `order`.
    private var sections: [(name: String, order: Int, items: () -> [NSMenuItem])] = []
    private var shownProgress: Double?
    private var shownPaused = false
    private var shownUpdate = false
    /// Only the update state draws its own colors, so only it follows the bar's light, dark or tinted look by hand.
    private var appearanceObservation: NSKeyValueObservation?

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.delegate = self
        statusItem.menu = menu
        refreshButton()
        observeModel()
        appearanceObservation = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.shownUpdate else { return }
                self.statusItem.button?.image = nil   // drawn again in the new appearance
                self.refreshButton()
            }
        }
    }

    private func observeModel() {
        withObservationTracking {
            _ = model.status
            _ = model.progress
            _ = model.updateAvailable
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshButton()
                self?.observeModel()
            }
        }
    }

    private func refreshButton() {
        guard let button = statusItem.button else { return }
        let progress = model.progress.map { ($0 * 50).rounded() / 50 }   // redraw in 2% steps, not every file
        let paused = model.status.paused, update = model.updateAvailable != nil
        if progress != shownProgress || paused != shownPaused || update != shownUpdate || button.image == nil {
            button.image = StatusIcon.image(progress: progress, paused: paused, update: update,
                                            appearance: button.effectiveAppearance)
            shownProgress = progress
            shownPaused = paused
            shownUpdate = update
        }
        button.toolTip = "Nookshaw — \(model.statusLine)"
    }

    /// Adds a feature's section, built afresh each time the menu opens (an empty list leaves it out). The feature
    /// adds it from its block in `AppController.startFeatures()`, builds the items in its own file, and brings its own
    /// separators; `order` keeps the sections where they belong whichever merged first.
    func addSection(_ name: String, order: Int, items: @escaping () -> [NSMenuItem]) {
        sections.append((name, order, items))
        sections.sort { ($0.order, $0.name) < ($1.order, $1.name) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem()
        let view = NSHostingView(rootView: MenuStatusView(model: model))
        view.frame.size = view.fittingSize
        header.view = view
        menu.addItem(header)
        menu.addItem(.separator())
        if let version = model.updateAvailable {
            menu.addItem(ActionMenuItem("Update to Nookshaw \(version)…") { [weak self] in self?.onCheckForUpdates() })
            menu.addItem(.separator())
        }

        if !model.hasFolders {
            menu.addItem(ActionMenuItem("Choose Folders to Search…") { [weak self] in self?.onChooseFolders() })
        }
        let search = ActionMenuItem("Search…") { [weak self] in self?.onSearch() }
        if let hotkey = model.hotkey, let (key, modifiers) = hotkey.menuEquivalent {
            search.keyEquivalent = key
            search.keyEquivalentModifierMask = modifiers
        }
        menu.addItem(search)
        menu.addItem(ActionMenuItem("Open Nookshaw") { [weak self] in self?.onOpenWindow() })
        for section in sections {
            for item in section.items() { menu.addItem(item) }
        }
        if model.hasFolders {
            menu.addItem(.separator())
            let paused = model.status.paused
            menu.addItem(ActionMenuItem(paused ? "Resume Indexing" : "Pause Indexing") { [weak self] in
                self?.onPauseChanged(!paused)
            })
        }
        switch model.download.phase {
        case .failed, .needed:
            menu.addItem(ActionMenuItem("Download the Model") { [weak self] in self?.model.download.start() })
        default:
            break
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Settings…", key: ",") { [weak self] in self?.onSettings() })
        if model.updateAvailable == nil, Updates.isConfigured {
            menu.addItem(ActionMenuItem("Check for Updates…") { [weak self] in self?.onCheckForUpdates() })
        }
        menu.addItem(ActionMenuItem("Quit Nookshaw", key: "q") { NSApp.terminate(nil) })
    }

    /// The menu as text, for the -debugMenu launch argument (menus can't be clicked from a script).
    func describeMenu() -> String {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu.items.map { item in
            if item.isSeparatorItem { return "—" }
            if item.view != nil { return "[\(model.statusLine)]" }
            return MeetingsController.loggedTitle(item) + (item.isEnabled ? "" : " (disabled)")
        }.joined(separator: " | ")
    }

    /// Runs a menu item by title, for -debugMenu.
    func performItem(titled title: String) {
        guard let item = item(titled: title), let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    /// The item with this title, in the menu as it would open now or in one of its submenus (for debug hooks).
    func item(titled title: String) -> NSMenuItem? {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        func find(in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let found = item.submenu.flatMap({ find(in: $0.items) }) { return found }
            }
            return nil
        }
        return find(in: menu.items)
    }
}

/// The top of the menu: the status line, a detail (where, or how long), and progress while there is some.
struct MenuStatusView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.statusLine)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
            if let progress = model.progress {
                NookProgressBar(value: progress, label: "Indexing")
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .frame(width: 280, alignment: .leading)
    }

    private var detail: String? {
        if model.download.isActive { return model.download.progressText }
        if case .failed(let message) = model.download.phase { return message }
        guard model.hasFolders else { return "Pick the folders it should search." }
        let missing = Set(model.status.missingRoots), unreadable = Set(model.status.unreadableRoots)
        let names = model.settings.roots.map { root in
            root.lastPathComponent + (missing.contains(root.path) ? " (not connected)"
                                      : unreadable.contains(root.path) ? " (no access)" : "")
        }
        return "In " + names.joined(separator: ", ")
    }
}

/// Makes an NSMenuItem that runs a closure.
private final class MenuAction: NSObject {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() { handler() }
}

func ActionMenuItem(_ title: String, key: String = "", handler: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: key)
    item.target = action
    item.representedObject = action  // `target` is weak; this keeps the action alive
    return item
}

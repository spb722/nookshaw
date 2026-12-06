import AppKit

extension ClipboardController {
    /// The menu bar's clipboard items, after Open Nookshaw: the window (with its shortcut), and Pause or Resume while
    /// recording is on.
    func menuItems() -> [NSMenuItem] {
        let open = ActionMenuItem("Clipboard History…") { [weak self] in self?.show() }
        if let combo = app.hotkeys.combo(.clipboard), let (key, modifiers) = combo.menuEquivalent {
            open.keyEquivalent = key
            open.keyEquivalentModifierMask = modifiers
        }
        guard settings.enabled else { return [open] }
        let pause = ActionMenuItem(isPaused ? "Resume Clipboard Recording" : "Pause Clipboard Recording") { [weak self] in
            self?.togglePaused()
        }
        return [open, pause]
    }
}

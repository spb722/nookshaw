import AppKit

extension KeyboardLockController {
    /// The menu-bar menu's item: Lock Keyboard for Cleaning, or Unlock Keyboard while locked, in the same place.
    func menuItems() -> [NSMenuItem] {
        guard state != .locked else {
            return [.separator(), ActionMenuItem("Unlock Keyboard") { [weak self] in self?.stopLock() }]
        }
        let lock = ActionMenuItem("Lock Keyboard for Cleaning") { [weak self] in self?.startLock() }
        lock.isEnabled = state == .unlocked
        if let combo = app.hotkeys.combo(.keyboardLock), let (key, mods) = combo.menuEquivalent {
            lock.keyEquivalent = key
            lock.keyEquivalentModifierMask = mods
        }
        return [.separator(), lock]
    }
}

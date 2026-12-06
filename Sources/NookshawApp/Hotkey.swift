import AppKit
import Carbon.HIToolbox

/// A key combination like "cmd+shift+space", as written in defaults (`hotkey`) or on the command line.
nonisolated struct KeyCombo: Equatable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String   // "⇧⌘Space"
    /// "cmd+shift+space": how it's saved.
    let spec: String
    /// The keycaps, in order: ["⇧", "⌘", "Space"].
    let caps: [String]

    private static let keys: [String: (code: Int, name: String)] = {
        var keys: [String: (Int, String)] = [
            "space": (kVK_Space, "Space"), "return": (kVK_Return, "↩"), "tab": (kVK_Tab, "⇥"),
            "escape": (kVK_Escape, "⎋"), "esc": (kVK_Escape, "⎋"), "slash": (kVK_ANSI_Slash, "/"),
            "period": (kVK_ANSI_Period, "."), "comma": (kVK_ANSI_Comma, ","), "semicolon": (kVK_ANSI_Semicolon, ";"),
            "quote": (kVK_ANSI_Quote, "'"), "backslash": (kVK_ANSI_Backslash, "\\"), "grave": (kVK_ANSI_Grave, "`"),
            "minus": (kVK_ANSI_Minus, "-"), "equal": (kVK_ANSI_Equal, "="),
        ]
        let letters: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8),
            ("9", kVK_ANSI_9),
        ]
        for (letter, code) in letters { keys[letter] = (code, letter.uppercased()) }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12]
        for (index, code) in functionKeys.enumerated() { keys["f\(index + 1)"] = (code, "F\(index + 1)") }
        return keys
    }()

    /// Parses "cmd+shift+space", "opt+space", "ctrl+opt+f"… Modifier names: cmd, shift, opt (alt), ctrl.
    init?(_ text: String) {
        var modifiers: UInt32 = 0
        var key: (code: Int, name: String)?
        for part in text.lowercased().split(whereSeparator: { $0 == "+" || $0 == "-" || $0 == " " }) {
            switch part {
            case "cmd", "command", "⌘": modifiers |= UInt32(cmdKey)
            case "shift", "⇧": modifiers |= UInt32(shiftKey)
            case "opt", "option", "alt", "⌥": modifiers |= UInt32(optionKey)
            case "ctrl", "control", "⌃": modifiers |= UInt32(controlKey)
            default:
                guard key == nil, let found = Self.keys[String(part)] else { return nil }
                key = found
            }
        }
        guard let key else { return nil }
        self.init(code: key.code, modifiers: modifiers)
    }

    /// From a key press (the shortcut recorder). Nil for keys it can't name, or without ⌘, ⌥ or ⌃ (only F-keys may go
    /// without; ⇧ alone would take a letter away from typing everywhere).
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        self.init(code: Int(keyCode), modifiers: modifiers)
    }

    private init?(code: Int, modifiers: UInt32) {
        guard let name = Self.names[code] else { return nil }
        let isFunctionKey = name.display.count > 1 && name.display.hasPrefix("F")
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 || isFunctionKey else { return nil }
        keyCode = UInt32(code)
        carbonModifiers = modifiers
        var caps: [String] = [], parts: [String] = []
        for (mask, symbol, word) in [(controlKey, "⌃", "ctrl"), (optionKey, "⌥", "opt"), (shiftKey, "⇧", "shift"),
                                     (cmdKey, "⌘", "cmd")] where modifiers & UInt32(mask) != 0 {
            caps.append(symbol)
            parts.append(word)
        }
        self.caps = caps + [name.display]
        display = caps.joined() + name.display
        spec = (parts + [name.spec]).joined(separator: "+")
    }

    /// Key code → its name in a spec ("space") and on a keycap ("Space").
    private static let names: [Int: (spec: String, display: String)] = {
        var names: [Int: (String, String)] = [:]
        for (spec, key) in keys.sorted(by: { $0.key.count > $1.key.count }) {   // "escape" wins over "esc"
            if names[key.code] == nil { names[key.code] = (spec, key.name) }
        }
        return names
    }()

    /// The macOS shortcut this combination would collide with, if it's one that's switched on (System Settings →
    /// Keyboard → Keyboard Shortcuts): macOS gets those keys first, so a hotkey there would never fire.
    var systemConflict: String? {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let taken = entries.contains { entry in
            (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && (entry[kHISymbolicHotKeyCode as String] as? Int) == Int(keyCode)
                && (entry[kHISymbolicHotKeyModifiers as String] as? Int).map { UInt32($0) & 0xFF00 } == carbonModifiers
        }
        guard taken else { return nil }
        switch (Int(keyCode), Int(carbonModifiers)) {
        case (kVK_Space, cmdKey): return "Spotlight uses \(display)"
        case (kVK_Space, cmdKey | optionKey): return "Finder's search window uses \(display)"
        case (kVK_Space, controlKey), (kVK_Space, controlKey | optionKey): return "Switching input sources uses \(display)"
        case (kVK_Space, controlKey | cmdKey): return "The emoji picker uses \(display)"
        case (kVK_ANSI_3, cmdKey | shiftKey), (kVK_ANSI_4, cmdKey | shiftKey), (kVK_ANSI_5, cmdKey | shiftKey):
            return "Screenshots use \(display)"
        default: return "macOS uses \(display) for one of its shortcuts"
        }
    }
}

extension KeyCombo {
    /// The combo as an NSMenuItem key equivalent, so the menu shows it next to Search….
    var menuEquivalent: (String, NSEvent.ModifierFlags)? {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        let name = display.trimmingCharacters(in: CharacterSet(charactersIn: "⌃⌥⇧⌘"))
        switch name {
        case "Space": return (" ", flags)
        case _ where name.count == 1: return (name.lowercased(), flags)
        default: return nil
        }
    }
}

/// A hotkey's name in `HotkeyCenter`: search's, and one per feature that has a hotkey. A feature names its own in its
/// own file:
///
///     extension HotkeyName { static let clipboard: HotkeyName = "clipboard" }
///
/// Each is saved under `settingsKey`: "hotkey" for search (its key from before there were others, so nothing moves),
/// "hotkey.<name>" for the rest. There, an empty string means the hotkey is off, and no value at all means the
/// feature's default (`AppController.registerHotkey`). A launch argument overrides it as it does every setting
/// (`-hotkey.clipboard ""` turns it off for one run).
nonisolated struct HotkeyName: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral,
                               CustomStringConvertible {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    var description: String { rawValue }

    static let search: HotkeyName = "search"

    var settingsKey: String { self == .search ? "hotkey" : "hotkey.\(rawValue)" }
}

/// Why `HotkeyCenter.register` turned a combination down.
nonisolated enum HotkeyProblem: Error, Equatable, Sendable {
    /// Another of Nookshaw's hotkeys has it.
    case usedBy(HotkeyName)
    /// Another app has it (or macOS refused it).
    case taken
}

/// The app's hotkeys by name: registers them, swaps one for a new combination (keeping the old one if the new one is
/// taken), and steps them all aside while a shortcut recorder listens, so pressing a current combination reaches the
/// recorder.
///
/// They share one Carbon handler, and each has its own `EventHotKeyID.id`, which the handler reads back to run only
/// that hotkey's action. (With a handler per hotkey and the same id for all, every handler ran on any of them.)
final class HotkeyCenter {
    private nonisolated struct Entry {
        let id: UInt32
        var combo: KeyCombo
        var action: () -> Void
        /// Nil while suspended.
        var ref: EventHotKeyRef?
    }

    nonisolated static let signature = OSType(0x4447_5550)   // "DGUP"
    nonisolated(unsafe) private var entries: [HotkeyName: Entry] = [:]   // touched only on the main thread and in deinit
    nonisolated(unsafe) private var handler: EventHandlerRef?
    private var nextID: UInt32 = 1
    /// A recorder is listening: nothing is registered, and `resume()` brings them all back.
    private(set) var isSuspended = false

    deinit {
        for entry in entries.values { if let ref = entry.ref { UnregisterEventHotKey(ref) } }
        if let handler { RemoveEventHandler(handler) }
    }

    func combo(_ name: HotkeyName) -> KeyCombo? { entries[name]?.combo }

    /// The hotkey that has `combo`, if one does.
    func name(using combo: KeyCombo) -> HotkeyName? { entries.first { $0.value.combo == combo }?.key }

    /// Makes `combo` `name`'s hotkey in place of its current one; a press runs `action`. Refused when another of the
    /// app's hotkeys has it or another app does, and then the current one stays.
    @discardableResult
    func register(name: HotkeyName, combo: KeyCombo, action: @escaping () -> Void) -> Result<Void, HotkeyProblem> {
        if let other = self.name(using: combo), other != name { return .failure(.usedBy(other)) }
        guard installHandler() else { return .failure(.taken) }
        if var entry = entries[name], entry.combo == combo, entry.ref != nil {
            entry.action = action
            entries[name] = entry
            return .success(())
        }
        let previous = entries[name]
        let id = previous?.id ?? takeID()
        if let ref = previous?.ref { UnregisterEventHotKey(ref) }   // the old one goes first, in case it's the same keys
        guard let ref = Self.registerCarbon(combo, id: id) else {
            if var previous {
                previous.ref = previous.ref == nil ? nil : Self.registerCarbon(previous.combo, id: id)
                entries[name] = previous
            }
            return .failure(.taken)
        }
        entries[name] = Entry(id: id, combo: combo, action: action, ref: ref)
        return .success(())
    }

    /// Turns `name`'s hotkey off.
    func unregister(name: HotkeyName) {
        guard let entry = entries.removeValue(forKey: name) else { return }
        if let ref = entry.ref { UnregisterEventHotKey(ref) }
    }

    func suspend() {
        guard !isSuspended, !entries.isEmpty else { return }
        isSuspended = true
        for (name, entry) in entries {
            if let ref = entry.ref { UnregisterEventHotKey(ref) }
            entries[name]?.ref = nil
        }
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for (name, entry) in entries where entry.ref == nil {   // one set while suspended is registered already
            entries[name]?.ref = Self.registerCarbon(entry.combo, id: entry.id)
            if entries[name]?.ref == nil { log("hotkey \(name): \(entry.combo.display) was taken meanwhile") }
        }
    }

    /// Whether `combo` is free: registered for a moment and let go (a press meanwhile carries id 0, which runs nothing).
    /// One of the app's own hotkeys counts as taken.
    static func isFree(_ combo: KeyCombo) -> Bool {
        guard let ref = registerCarbon(combo, id: 0) else { return false }
        UnregisterEventHotKey(ref)
        return true
    }

    /// Sends `name`'s hotkey event through the Carbon handler, as a press would (for `-debugHotkeys`: no key is
    /// pressed, so it needs no Accessibility permission and never reaches another app).
    @discardableResult
    func simulatePress(_ name: HotkeyName) -> Bool {
        guard let entry = entries[name] else { return false }
        var event: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(),
                          EventAttributes(kEventAttributeNone), &event) == noErr, let event else { return false }
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: Self.signature, id: entry.id)
        guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                MemoryLayout<EventHotKeyID>.size, &id) == noErr else { return false }
        return SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
    }

    fileprivate func pressed(_ id: UInt32) {
        // A suspended hotkey can't be pressed; only a simulated event could get here.
        guard let (name, entry) = entries.first(where: { $0.value.id == id }), entry.ref != nil else { return }
        log("hotkey: \(name) pressed")
        entry.action()
    }

    private func takeID() -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), hotkeyPressed, 1, &spec, me, &handler) == noErr else {
            handler = nil
            return false
        }
        return true
    }

    private static func registerCarbon(_ combo: KeyCombo, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, EventHotKeyID(signature: signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        return status == noErr ? ref : nil
    }
}

/// Carbon delivers hotkey events on the main thread.
private nonisolated func hotkeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?,
                                       _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID) == noErr,
          hotKeyID.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
    let address = UInt(bitPattern: userData), id = hotKeyID.id
    MainActor.assumeIsolated {
        let center = Unmanaged<HotkeyCenter>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
        center.pressed(id)
    }
    return noErr
}

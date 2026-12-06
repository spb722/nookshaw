import AppKit
import NookshawKit

/// What blocks the keyboard during a lock: the real event tap, or in debug runs a simulated one that blocks nothing.
/// Both hand their events to the controller through `KeyboardLockTap.classify`, so a simulated run checks the same
/// decisions the real tap makes.
protocol KeyboardBlocker: AnyObject {
    /// Nil once the block is confirmed active, else why it couldn't be made.
    func start() -> String?
    /// Turns the block back on after macOS turned it off; whether it's on again.
    func reenable() -> Bool
    /// Removes the block. Safe to call more than once.
    func stop()
    var isActive: Bool { get }
}

/// The session-level active event tap, made only by `start()` (a lock) and gone after `stop()`. It runs before every
/// app and before Carbon hot keys, so Nookshaw's own shortcuts are swallowed too. A crash takes it down with the process,
/// so the keyboard can't stay blocked.
final class KeyboardLockTap: KeyboardBlocker {
    /// Never in a test run: offscreen runs, runs with any debug hook or `-debug…` argument and dev-suite runs can't
    /// make the real tap, whatever path they take to `startLock()` (the menu, the shortcut, `nook lock`), so a debug
    /// run can never take the keyboard from whoever is at the Mac.
    static var allowed: Bool {
        !AppController.offscreen && !DebugHooks.drivesUI
            && KeyboardLockRules.realTapAllowed(arguments: ProcessInfo.processInfo.arguments)
    }

    /// NX_SYSDEFINED: media, volume and brightness keys arrive as this, with subtype 8 (NX_SUBTYPE_AUX_CONTROL_BUTTONS).
    static let systemDefined = CGEventType(rawValue: 14)!

    static let mask: CGEventMask = [CGEventType.keyDown, .keyUp, .flagsChanged, systemDefined]
        .reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }

    /// Reads what `KeyboardLockRules.classify` needs from the event, and only that.
    static func classify(_ type: CGEventType, _ event: CGEvent) -> KeyboardLockEvent {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            return KeyboardLockRules.classify(.tapDisabled)
        case .keyDown:
            return KeyboardLockRules.classify(.keyDown, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                              autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp:
            return KeyboardLockRules.classify(.keyUp)
        case .flagsChanged:
            return KeyboardLockRules.classify(.flagsChanged)
        case systemDefined:
            return KeyboardLockRules.classify(.systemDefined, subtype: NSEvent(cgEvent: event)?.subtype.rawValue)
        default:
            return KeyboardLockRules.classify(.other)
        }
    }

    private let onEvent: (KeyboardLockEvent) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    init(onEvent: @escaping (KeyboardLockEvent) -> Void) {
        self.onEvent = onEvent
    }

    var isActive: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func start() -> String? {
        guard Self.allowed else { return "The keyboard can't be blocked in a test run" }
        guard tap == nil else { return isActive ? nil : "The keyboard block is off" }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: Self.mask, callback: keyboardLockTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            return "macOS didn't allow Nookshaw to block the keyboard"
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        guard isActive else {
            stop()
            return "macOS made the keyboard block but didn't turn it on"
        }
        return nil
    }

    func reenable() -> Bool {
        guard let tap else { return false }
        CGEvent.tapEnable(tap: tap, enable: true)
        return isActive
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
    }

    /// On the main run loop (where the source is). Kept short: macOS turns off a tap whose callback is slow. Whether
    /// the event is swallowed.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let kind = Self.classify(type, event)
        if kind != .swallow { onEvent(kind) }
        return kind == .escape || kind == .swallow
    }
}

private nonisolated func keyboardLockTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                                 info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    // The source is on the main run loop, so this runs on the main thread.
    nonisolated(unsafe) let (sentEvent, sentInfo) = (event, info)
    let swallowed = MainActor.assumeIsolated {
        Unmanaged<KeyboardLockTap>.fromOpaque(sentInfo).takeUnretainedValue().handle(type, sentEvent)
    }
    return swallowed ? nil : Unmanaged.passUnretained(event)
}

/// Debug runs' stand-in (`-debugLockSimulate`): blocks nothing, and is fed made-up events (never posted) through the
/// same `classify` the real tap uses.
final class SimulatedKeyboardBlocker: KeyboardBlocker {
    var startFailure: String?
    var reenableWorks = true
    private(set) var isActive = false
    private let onEvent: (KeyboardLockEvent) -> Void

    init(onEvent: @escaping (KeyboardLockEvent) -> Void) {
        self.onEvent = onEvent
    }

    func start() -> String? {
        if let startFailure { return startFailure }
        isActive = true
        return nil
    }

    func reenable() -> Bool {
        isActive = reenableWorks
        return isActive
    }

    func stop() { isActive = false }

    /// The block goes off with no event, as when Accessibility is turned off mid-lock.
    func goOffSilently() { isActive = false }

    /// A key as the tap would see it: `escape`, `escape-repeat`, `a`…, `media` or `disabled`. Nil for an unknown one.
    func feed(_ key: String) -> KeyboardLockEvent? {
        let made: (CGEventType, CGEvent)?
        switch key {
        case "disabled":
            isActive = false
            made = CGEvent(source: nil).map { (.tapDisabledByTimeout, $0) }
        case "media":
            // Volume up, as the special keys send it: data1 = key << 16 | down << 8.
            made = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: KeyboardLockRules.auxControlButtons,
                                      data1: (0 << 16) | (0xA << 8), data2: -1)?.cgEvent
                .map { (KeyboardLockTap.systemDefined, $0) }
        default:
            let code: CGKeyCode? = key.hasPrefix("esc") ? 53 : Self.letters[key]
            made = code.flatMap { CGEvent(keyboardEventSource: nil, virtualKey: $0, keyDown: true) }.map { event in
                if key.hasSuffix("-repeat") { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
                return (.keyDown, event)
            }
        }
        guard let (type, event) = made else { return nil }
        let kind = KeyboardLockTap.classify(type, event)
        onEvent(kind)
        return kind
    }

    private static let letters: [String: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "x": 7, "q": 12, "space": 49,
                                                       "return": 36, "tab": 48, "cmd": 55]
}

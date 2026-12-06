import Foundation

/// What the lock does with one event.
public enum KeyboardLockEvent: Sendable, Equatable {
    /// A fresh Esc press (not an auto-repeat): counts toward unlocking, and is swallowed too.
    case escape
    /// Any other keyboard event: swallowed.
    case swallow
    /// Not the keyboard's (a mouse's system event): goes on.
    case pass
    /// macOS turned the tap off (it took too long, or secure input): the event goes on, the tap must come back.
    case tapDisabled
}

/// The lock's decisions that need no event tap, kept here so they're unit-tested: what an event is, the timeout a
/// lock gets, and whether a run may make the real tap at all. The app's tap reads the event's fields and asks these.
public enum KeyboardLockRules {
    /// The kinds of event the tap sees, as far as the lock cares.
    public enum Kind: Sendable, Equatable {
        case keyDown, keyUp, flagsChanged, systemDefined, tapDisabled, other
    }

    public static let escapeKeyCode: Int64 = 53
    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS: media, volume and brightness keys' subtype of a system-defined event.
    public static let auxControlButtons: Int16 = 8

    /// `subtype` is a system-defined event's (nil if it couldn't be read).
    public static func classify(_ kind: Kind, keyCode: Int64 = 0, autorepeat: Bool = false,
                                subtype: Int16? = nil) -> KeyboardLockEvent {
        switch kind {
        case .tapDisabled:
            return .tapDisabled
        case .keyDown:
            return !autorepeat && keyCode == escapeKeyCode ? .escape : .swallow
        case .keyUp, .flagsChanged:
            return .swallow
        case .systemDefined:
            // Only the special keys' kind: other system-defined events can come from the mouse, which keeps working.
            return subtype == auxControlButtons ? .swallow : .pass
        case .other:
            return .pass
        }
    }

    /// The lock's timeout from what Settings stored (nil: nothing stored), kept within 30 s – 10 min.
    public static func timeout(stored: TimeInterval?) -> TimeInterval {
        guard let stored, !stored.isNaN else { return KeyboardLockSession.defaultTimeout }
        return min(600, max(30, stored))
    }

    /// Whether a run launched with `arguments` may make the real tap. Never in a run with any `-debug…` argument
    /// (hooks, `-debugOffscreen`, even set to NO) or on a dev `-defaultsSuite` (`….dev.…`): a test run that takes a
    /// path to `startLock()` other than the simulated block must not take the keyboard from whoever is at the Mac.
    public static func realTapAllowed(arguments: [String]) -> Bool {
        let launch = arguments.dropFirst()
        if launch.contains(where: { $0.hasPrefix("-debug") }) { return false }
        if let index = launch.firstIndex(of: "-defaultsSuite"), launch.index(after: index) < launch.endIndex,
           launch[launch.index(after: index)].contains(".dev") {
            return false
        }
        return true
    }
}

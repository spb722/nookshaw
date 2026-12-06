import NookshawKit
import Foundation

extension HotkeyName {
    /// Starts a keyboard lock. Off unless the user sets one (`hotkey.keyboardLock`).
    static let keyboardLock: HotkeyName = "keyboardLock"
}

/// The keyboard lock's settings, read and saved through `AppSettings.defaults`, so launch arguments override them
/// (`-keyboardLockTimeout 30`) and `-defaultsSuite` keeps test runs apart. Read afresh for each lock, so a change in
/// Settings applies to the next one. The optional shortcut is `hotkey.keyboardLock`, not here.
nonisolated struct KeyboardLockSettings: Sendable, Equatable {
    /// The overlay is solid black (dust shows), with only small text and the Unlock button.
    var blackScreen: Bool
    /// Seconds until the lock ends by itself, kept within 30 s – 10 min whatever was stored.
    var timeout: TimeInterval

    static let timeoutRange: ClosedRange<TimeInterval> = 30...600
    /// What Settings offers.
    static let timeoutChoices: [TimeInterval] = [30, 60, 120, 180, 300, 600]

    static func load() -> KeyboardLockSettings {
        let defaults = AppSettings.defaults
        let stored = defaults.object(forKey: "keyboardLockTimeout") == nil
            ? nil : defaults.double(forKey: "keyboardLockTimeout")
        return KeyboardLockSettings(blackScreen: defaults.bool(forKey: "keyboardLockBlackScreen"),
                                    timeout: KeyboardLockRules.timeout(stored: stored))
    }

    static func clamped(_ timeout: TimeInterval) -> TimeInterval {
        KeyboardLockRules.timeout(stored: timeout)
    }

    static func save(blackScreen: Bool) { AppSettings.defaults.set(blackScreen, forKey: "keyboardLockBlackScreen") }
    static func save(timeout: TimeInterval) { AppSettings.defaults.set(clamped(timeout), forKey: "keyboardLockTimeout") }
}

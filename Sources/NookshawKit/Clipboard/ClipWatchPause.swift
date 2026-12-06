import Foundation

/// Why the clipboard watcher stops looking even though recording is on: the displays sleep, the screen is locked, or
/// the user's session was switched away. Each has its own start and end notification, so one ending leaves the others:
/// a display that wakes to the lock screen keeps it stopped until the unlock.
public struct ClipWatchPause: Equatable, Sendable {
    public enum Reason: String, Sendable, CaseIterable {
        case displayAsleep, locked, sessionInactive
    }

    public private(set) var reasons: Set<Reason> = []

    public init() {}

    public var isPaused: Bool { !reasons.isEmpty }

    /// True when it changed.
    @discardableResult
    public mutating func set(_ reason: Reason, _ on: Bool) -> Bool {
        on ? reasons.insert(reason).inserted : reasons.remove(reason) != nil
    }
}

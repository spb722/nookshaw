import Foundation

/// Unlock decisions only; the caller supplies time and filters out Esc auto-repeat.
public struct KeyboardLockSession: Sendable, Equatable {
    public enum UnlockReason: Sendable, Equatable {
        case escape
        case timeout
    }

    public enum Outcome: Sendable, Equatable {
        case locked
        case unlock(UnlockReason)
    }

    public static let escapeWindow: TimeInterval = 3
    public static let requiredEscapePresses = 5
    public static let defaultTimeout: TimeInterval = 120
    public let startTime: Date
    public let timeout: TimeInterval
    public private(set) var outcome: Outcome = .locked
    private var escapePresses: [Date] = []

    public init(startTime: Date, timeout: TimeInterval = Self.defaultTimeout) {
        self.startTime = startTime
        self.timeout = timeout.isNaN ? Self.defaultTimeout : min(600, max(30, timeout))
    }

    @discardableResult
    public mutating func escPressed(at time: Date) -> Outcome {
        guard tick(at: time) == .locked else { return outcome }
        guard time >= startTime else { return outcome }
        escapePresses.append(time)
        if escCount(at: time) >= Self.requiredEscapePresses {
            outcome = .unlock(.escape)
        }
        return outcome
    }

    @discardableResult
    public mutating func tick(at time: Date) -> Outcome {
        guard outcome == .locked else { return outcome }
        escapePresses.removeAll { time.timeIntervalSince($0) > Self.escapeWindow }
        if remaining(at: time) == 0 { outcome = .unlock(.timeout) }
        return outcome
    }

    public func remaining(at time: Date) -> TimeInterval {
        max(0, min(timeout, timeout - time.timeIntervalSince(startTime)))
    }

    public func escCount(at time: Date) -> Int {
        escapePresses.filter {
            let age = time.timeIntervalSince($0)
            return age >= 0 && age <= Self.escapeWindow
        }.count
    }
}

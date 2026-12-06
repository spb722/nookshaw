import Foundation

/// Whether the clipboard's background batch (image text, then meaning data) runs now, and if not, when to look again.
/// It runs only when the power rules allow heavy work, no indexing batch is running, and it's worth it: the text model
/// is already running, or enough items wait, or the oldest has waited long, or the window was just opened. Nothing
/// polls: a power change, a copy or the window opening looks again, and a timer is set only for a moment known ahead
/// (the oldest item's deadline, or a later look while indexing runs).
public enum ClipBatchGate {
    public static let enoughWaiting = 20
    public static let longWait: TimeInterval = 30 * 60
    /// While indexing runs, how long until the next look (indexing sends no word when it ends).
    public static let indexingRecheck: TimeInterval = 300

    public enum Decision: Equatable, Sendable {
        case run
        /// `recheck` nil: wait for a nudge (a power change, a copy, the window).
        case wait(reason: String, recheck: Date?)
    }

    public static func decide(pending: Int, oldest: Date?, now: Date, powerBlocker: String?, indexing: Bool,
                              encoderRunning: Bool, windowJustOpened: Bool) -> Decision {
        guard pending > 0 else { return .wait(reason: "nothing waits", recheck: nil) }
        if let powerBlocker { return .wait(reason: powerBlocker, recheck: nil) }
        if indexing { return .wait(reason: "indexing is running", recheck: now.addingTimeInterval(indexingRecheck)) }
        let deadline = oldest?.addingTimeInterval(longWait)
        let waitedLong = deadline.map { now >= $0 } ?? false
        guard encoderRunning || pending >= enoughWaiting || waitedLong || windowJustOpened else {
            return .wait(reason: "fewer than \(enoughWaiting), none older than 30 minutes", recheck: deadline)
        }
        return .run
    }
}

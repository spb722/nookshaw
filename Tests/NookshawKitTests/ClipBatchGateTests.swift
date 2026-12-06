import Foundation
import Testing
@testable import NookshawKit

/// When the clipboard's background batch runs (`ClipBatchGate`), and that waiting never means polling: a power block
/// waits for the power change, and a few fresh items wait for the oldest one's deadline only (review m5).
@Suite struct ClipBatchGateTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func decide(pending: Int = 3, oldestAgo: TimeInterval? = 60, power: String? = nil, indexing: Bool = false,
                encoder: Bool = false, window: Bool = false) -> ClipBatchGate.Decision {
        ClipBatchGate.decide(pending: pending, oldest: oldestAgo.map { now.addingTimeInterval(-$0) }, now: now,
                             powerBlocker: power, indexing: indexing, encoderRunning: encoder, windowJustOpened: window)
    }

    @Test func nothingWaitingSetsNoTimer() {
        #expect(decide(pending: 0, oldestAgo: nil) == .wait(reason: "nothing waits", recheck: nil))
    }

    @Test func powerRulesWaitForThePowerChangeNotATimer() {
        for blocker in ["on battery", "Low Power Mode", "Mac is warm"] {
            #expect(decide(pending: 50, oldestAgo: 3600, power: blocker, encoder: true, window: true)
                    == .wait(reason: blocker, recheck: nil))
        }
    }

    @Test func indexingWaitsAndLooksAgainLater() {
        #expect(decide(pending: 50, indexing: true)
                == .wait(reason: "indexing is running", recheck: now.addingTimeInterval(ClipBatchGate.indexingRecheck)))
    }

    @Test func aFewFreshItemsWaitForTheOldestDeadline() {
        let decision = decide(pending: 3, oldestAgo: 60)
        #expect(decision == .wait(reason: "fewer than 20, none older than 30 minutes",
                                  recheck: now.addingTimeInterval(ClipBatchGate.longWait - 60)))
    }

    @Test func runsWhenWorthIt() {
        #expect(decide(pending: 20) == .run)
        #expect(decide(oldestAgo: ClipBatchGate.longWait) == .run)
        #expect(decide(encoder: true) == .run)
        #expect(decide(window: true) == .run)
    }
}

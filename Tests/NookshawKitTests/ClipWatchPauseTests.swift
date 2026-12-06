import Foundation
import Testing
@testable import NookshawKit

/// The watcher's reasons to stop (`ClipWatchPause`) are kept apart, so the display waking on the lock screen doesn't
/// start it again before the unlock (review m3).
@Suite struct ClipWatchPauseTests {
    @Test func displayWakingOnTheLockScreenStaysPaused() {
        var pause = ClipWatchPause()
        #expect(!pause.isPaused)
        pause.set(.locked, true)
        pause.set(.displayAsleep, true)
        pause.set(.displayAsleep, false)   // a mouse move wakes the display to the lock screen
        #expect(pause.isPaused && pause.reasons == [.locked])
        pause.set(.locked, false)
        #expect(!pause.isPaused)
    }

    @Test func repeatedNotificationsChangeNothing() {
        var pause = ClipWatchPause()
        let ended = pause.set(.sessionInactive, false)
        let started = pause.set(.sessionInactive, true)
        let again = pause.set(.sessionInactive, true)
        #expect(!ended && started && !again)
        #expect(pause.reasons == [.sessionInactive])
    }
}

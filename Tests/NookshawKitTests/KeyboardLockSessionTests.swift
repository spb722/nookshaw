import Foundation
import Testing
@testable import NookshawKit

@Suite struct KeyboardLockSessionTests {
    private let start = Date(timeIntervalSince1970: 1_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func fivePressesAtTheInclusiveWindowBoundaryUnlock() {
        var session = KeyboardLockSession(startTime: start)
        for time in [0.0, 0.5, 1, 2] {
            #expect(session.escPressed(at: at(time)) == .locked)
        }
        #expect(session.escPressed(at: at(3)) == .unlock(.escape))
        #expect(session.escCount(at: at(3)) == 5)
    }

    @Test func fivePressesOverMoreThanThreeSecondsDoNotUnlock() {
        var session = KeyboardLockSession(startTime: start)
        for time in [0.0, 1, 2, 3, 3.001] {
            #expect(session.escPressed(at: at(time)) == .locked)
        }
        #expect(session.escCount(at: at(3.001)) == 4)
    }

    @Test func oldPressesExpireAndRecentPressesStillUnlock() {
        var session = KeyboardLockSession(startTime: start)
        session.escPressed(at: at(0))
        session.escPressed(at: at(1))
        #expect(session.escCount(at: at(3)) == 2)
        #expect(session.escCount(at: at(3.001)) == 1)
        #expect(session.escCount(at: at(4.001)) == 0)
        for time in [5.0, 5.5, 6, 7] {
            #expect(session.escPressed(at: at(time)) == .locked)
        }
        #expect(session.escPressed(at: at(8)) == .unlock(.escape))
    }

    @Test func otherKeysDoNotResetProgress() {
        var session = KeyboardLockSession(startTime: start)
        for time in [0.0, 0.5, 1] { session.escPressed(at: at(time)) }
        // The controller ignores other keys and repeat events; countdown ticks do not reset the window.
        #expect(session.tick(at: at(1.5)) == .locked)
        #expect(session.escCount(at: at(1.5)) == 3)
        session.escPressed(at: at(2))
        #expect(session.escPressed(at: at(2.5)) == .unlock(.escape))
    }

    @Test func timeoutAtExactlyTheLimit() {
        var session = KeyboardLockSession(startTime: start)
        #expect(session.timeout == 120)
        #expect(session.tick(at: at(119.999)) == .locked)
        #expect(session.tick(at: at(120)) == .unlock(.timeout))
        #expect(session.tick(at: at(121)) == .unlock(.timeout))
    }

    @Test func timeoutWinsWhenTheFifthPressArrivesAtTheDeadline() {
        var session = KeyboardLockSession(startTime: start, timeout: 30)
        for time in [27.0, 28, 29, 29.5] { session.escPressed(at: at(time)) }
        #expect(session.escPressed(at: at(30)) == .unlock(.timeout))
    }

    @Test func timeoutClampsAndHandlesNonFiniteSettings() {
        #expect(KeyboardLockSession(startTime: start, timeout: 5).timeout == 30)
        #expect(KeyboardLockSession(startTime: start, timeout: 3600).timeout == 600)
        #expect(KeyboardLockSession(startTime: start, timeout: -.infinity).timeout == 30)
        #expect(KeyboardLockSession(startTime: start, timeout: .infinity).timeout == 600)
        #expect(KeyboardLockSession(startTime: start, timeout: .nan).timeout == 120)
    }

    @Test func remainingAndCountArePureQueries() {
        var session = KeyboardLockSession(startTime: start)
        session.escPressed(at: at(1))
        session.escPressed(at: at(2))
        #expect(session.remaining(at: at(-5)) == 120)
        #expect(session.remaining(at: at(12.5)) == 107.5)
        #expect(session.remaining(at: at(500)) == 0)
        #expect(session.escCount(at: at(2)) == 2)
        #expect(session.escCount(at: at(5)) == 1)
        #expect(session.escCount(at: at(5.001)) == 0)
        #expect(session.outcome == .locked)
        #expect(session.escCount(at: at(2)) == 2)
    }

    @Test func unlockIsTerminalAndCopiesHaveIndependentState() {
        var session = KeyboardLockSession(startTime: start)
        var copy = session
        for time in [0.0, 0.5, 1, 2, 3] { session.escPressed(at: at(time)) }
        #expect(session.tick(at: at(200)) == .unlock(.escape))
        #expect(session.escPressed(at: at(201)) == .unlock(.escape))
        #expect(copy.escCount(at: at(3)) == 0)
        #expect(copy.tick(at: at(120)) == .unlock(.timeout))
    }
}

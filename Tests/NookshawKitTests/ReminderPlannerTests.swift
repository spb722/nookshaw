import Foundation
import Testing
@testable import NookshawKit

@Suite struct ReminderPlannerTests {
    let start = ISO8601DateFormatter().date(from: "2026-10-20T10:00:00Z")!

    @Test func defaultCustomAndAtStartLead() {
        let candidate = candidate()
        let before = ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(-180))
        #expect(before.due.isEmpty)
        #expect(before.nextWake == start.addingTimeInterval(-60))
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(-60)).due == [candidate])
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(-300), leadTime: 300).due == [candidate])
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(-1), leadTime: 0).nextWake == start)
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start, leadTime: 0).due == [candidate])
        // The timer aimed at the start fires a little late: the at-start reminder still goes out, but not long after.
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(0.05), leadTime: 0).due == [candidate])
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(2), leadTime: 0).due == [candidate])
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(2), leadTime: 0,
                                     alreadyDelivered: [candidate.deliveryKey]).due.isEmpty)
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(ReminderPlanner.atStartGrace),
                                     leadTime: 0).due.isEmpty)
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start.addingTimeInterval(0.05)).due.isEmpty)
        #expect(ReminderPlanner.plan(candidates: [candidate], now: start).due.isEmpty)
    }

    @Test func eligibilityAndOff() {
        var events = CalendarEvent.AttendanceStatus.allCases.map {
            CalendarEvent(id: $0.rawValue, title: "Meeting", start: start, end: start.addingTimeInterval(3600), calendarID: "work", myStatus: $0)
        }
        events += [CalendarEvent(id: "allDay", title: "Holiday", start: start, end: start.addingTimeInterval(3600), isAllDay: true, calendarID: "work"),
                   CalendarEvent(id: "cancelled", title: "Cancelled", start: start, end: start.addingTimeInterval(3600), calendarID: "work", isCancelled: true),
                   CalendarEvent(id: "excluded", title: "Excluded", start: start, end: start.addingTimeInterval(3600), calendarID: "hidden")]
        let candidates = ReminderPlanner.candidates(from: events, excludedCalendarIDs: ["hidden"])
        let plan = ReminderPlanner.plan(candidates: candidates, now: start.addingTimeInterval(-60))
        #expect(Set(plan.due.map { $0.event.id }) == ["accepted", "tentative", "pending", "none"])
        let off = ReminderPlanner.plan(candidates: candidates, now: start.addingTimeInterval(-60), remindersOn: false)
        #expect(off.due.isEmpty)
        #expect(off.nextWake == nil)
        #expect(candidate().hasLink)
        #expect(!candidates[0].hasLink)
    }

    @Test func deliveryLedgerRescheduleRecurringAndDuplicates() {
        let first = candidate()
        let delivered: Set<String> = [first.deliveryKey]
        #expect(ReminderPlanner.plan(candidates: [first], now: start.addingTimeInterval(-30), alreadyDelivered: delivered).due.isEmpty)
        let moved = candidate(start: start.addingTimeInterval(3600))
        #expect(first.deliveryKey != moved.deliveryKey)
        #expect(ReminderPlanner.plan(candidates: [moved], now: start.addingTimeInterval(-60), alreadyDelivered: delivered).nextWake == moved.start.addingTimeInterval(-60))
        #expect(ReminderPlanner.plan(candidates: [moved], now: moved.start.addingTimeInterval(-60), alreadyDelivered: delivered).due == [moved])
        #expect(ReminderPlanner.plan(candidates: [moved], now: moved.start.addingTimeInterval(-30), alreadyDelivered: [moved.deliveryKey]).due.isEmpty)
        let recurring = candidate(start: start.addingTimeInterval(86400))
        #expect(recurring.id != first.id)
        #expect(ReminderPlanner.plan(candidates: [first, recurring], now: recurring.start.addingTimeInterval(-60), alreadyDelivered: delivered).due == [recurring])
        #expect(ReminderPlanner.plan(candidates: [first, first], now: start.addingTimeInterval(-60)).due == [first])
        let cancelled = ReminderCandidate(event: CalendarEvent(id: "recurring", title: "Standup", start: start,
            end: start.addingTimeInterval(1800), calendarID: "work", isCancelled: true))
        let cancelledPlan = ReminderPlanner.plan(candidates: [cancelled], now: start.addingTimeInterval(-60))
        #expect(cancelledPlan.due.isEmpty)
        #expect(cancelledPlan.nextWake == nil)
        let now = start.addingTimeInterval(86400 * 3)
        let ledger = ["old": now.addingTimeInterval(-172801), "boundary": now.addingTimeInterval(-172800), "future": now.addingTimeInterval(100)]
        #expect(Set(ReminderPlanner.pruneLedger(ledger, now: now).keys) == ["boundary", "future"])
        // Re-reading the persisted dates and keys cannot change reminder eligibility.
        let restored = ReminderPlanner.pruneLedger([first.deliveryKey: first.start], now: start.addingTimeInterval(-30))
        #expect(ReminderPlanner.plan(candidates: [first], now: start.addingTimeInterval(-30), alreadyDelivered: Set(restored.keys)).due.isEmpty)
    }

    @Test func wakeAndClockChanges() {
        let meeting = candidate()
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(-20)).due == [meeting])
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(20)).due.isEmpty)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(20)).nextWake == nil)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(-120)).nextWake == start.addingTimeInterval(-60))
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(-60), alreadyDelivered: [meeting.deliveryKey]).due.isEmpty)
    }

    @Test(arguments: ["2026-03-08T10:00:30Z", "2026-11-01T09:00:30Z"]) func zoneAndDST(iso: String) {
        let absolute = ISO8601DateFormatter().date(from: iso)!
        let meeting = candidate(start: absolute)
        let now = absolute.addingTimeInterval(-300)
        let utc = ReminderPlanner.plan(candidates: [meeting], now: now, countdownOn: true, timeZone: TimeZone(identifier: "UTC")!)
        let la = ReminderPlanner.plan(candidates: [meeting], now: now, countdownOn: true, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let india = ReminderPlanner.plan(candidates: [meeting], now: now, countdownOn: true, timeZone: TimeZone(identifier: "Asia/Kolkata")!)
        #expect(utc == la)
        #expect(la == india)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: now, timeZone: TimeZone(identifier: "America/Los_Angeles")!).nextWake == absolute.addingTimeInterval(-60))
        #expect(ReminderPlanner.plan(candidates: [meeting], now: absolute.addingTimeInterval(-60), timeZone: TimeZone(identifier: "America/Los_Angeles")!).due == [meeting])
    }

    @Test func countdownWakesOnlyWhenNeeded() {
        let meeting = candidate()
        let far = start.addingTimeInterval(-10800)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: far).nextWake == start.addingTimeInterval(-60))
        let countdownOnly = ReminderPlanner.plan(candidates: [meeting], now: far, remindersOn: false, countdownOn: true)
        #expect(countdownOnly.nextWake == start.addingTimeInterval(-900))
        #expect(countdownOnly.countdown == nil)
        let visible = ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(-300), countdownOn: true)
        #expect(visible.countdown == meeting)
        #expect(visible.nextWake == start.addingTimeInterval(-240))
        let last = ReminderPlanner.plan(candidates: [meeting], now: start.addingTimeInterval(-10), countdownOn: true, alreadyDelivered: [meeting.deliveryKey])
        #expect(last.nextWake == start)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start, countdownOn: true).countdown == nil)
        #expect(ReminderPlanner.plan(candidates: [meeting], now: start, countdownOn: true).nextWake == nil)
        #expect(ReminderPlanner.plan(candidates: [], now: far, countdownOn: true).nextWake == nil)
        let oddStart = candidate(start: start.addingTimeInterval(25))
        let odd = ReminderPlanner.plan(candidates: [oddStart], now: start.addingTimeInterval(-300), remindersOn: false, countdownOn: true)
        #expect(odd.nextWake == start.addingTimeInterval(-275))
        let following = candidate(start: start.addingTimeInterval(300))
        #expect(ReminderPlanner.plan(candidates: [meeting, following], now: start, countdownOn: true).countdown == following)
    }

    private func candidate(start: Date? = nil) -> ReminderCandidate {
        let start = start ?? self.start
        return ReminderCandidate(event: CalendarEvent(id: "recurring", title: "Standup", start: start,
            end: start.addingTimeInterval(1800), calendarID: "work", url: URL(string: "https://zoom.us/j/123")))
    }
}

import Foundation
import Testing
@testable import NookshawKit

@Suite struct MeetingFilterTests {
    @Test func windowMidnightAndInProgress() {
        let now = date("2026-10-20T23:59:00Z")
        let events = [event("ended", "2026-10-20T22:00:00Z", "2026-10-20T23:59:00Z"),
                      event("ongoing", "2026-10-20T23:50:00Z", "2026-10-21T00:20:00Z"),
                      event("tomorrow", "2026-10-21T23:59:00Z", "2026-10-22T00:10:00Z"),
                      event("outside", "2026-10-22T00:00:00Z", "2026-10-22T01:00:00Z")]
        #expect(MeetingFilter.events(events, now: now, calendar: calendar()).map(\.id) == ["ongoing", "tomorrow"])
        #expect(MeetingFilter.window(now: now, calendar: calendar()).end == date("2026-10-22T00:00:00Z"))
        let midnight = date("2026-10-21T00:00:00Z")
        #expect(MeetingFilter.events(events, now: midnight, calendar: calendar()).map(\.id) == ["ongoing", "tomorrow", "outside"])
    }

    @Test(arguments: [
        ("2026-03-07T08:00:00Z", "2026-03-09T07:00:00Z", 47.0),
        ("2026-10-31T07:00:00Z", "2026-11-02T08:00:00Z", 49.0)
    ]) func dstWindow(fixture: (String, String, Double)) {
        let now = date(fixture.0)
        let end = date(fixture.1)
        let cal = calendar("America/Los_Angeles")
        #expect(MeetingFilter.window(now: now, calendar: cal).end == end)
        #expect(end.timeIntervalSince(now) == fixture.2 * 3600)
        let inside = CalendarEvent(id: "inside", title: "Inside", start: end.addingTimeInterval(-1), end: end.addingTimeInterval(60), calendarID: "work")
        let outside = CalendarEvent(id: "outside", title: "Outside", start: end, end: end.addingTimeInterval(60), calendarID: "work")
        #expect(MeetingFilter.events([outside, inside], now: now, calendar: cal).map(\.id) == ["inside"])
    }

    @Test func statusesCalendarsAndCancellation() {
        let now = date("2026-10-20T09:00:00Z")
        var events = CalendarEvent.AttendanceStatus.allCases.map {
            CalendarEvent(id: $0.rawValue, title: "Event", start: now, end: now.addingTimeInterval(600), calendarID: "work", myStatus: $0)
        }
        events += [CalendarEvent(id: "cancelled", title: "Cancelled", start: now, end: now.addingTimeInterval(600), calendarID: "work", isCancelled: true),
                   CalendarEvent(id: "excluded", title: "Excluded", start: now, end: now.addingTimeInterval(600), calendarID: "holidays"),
                   CalendarEvent(id: "new", title: "New calendar", start: now, end: now.addingTimeInterval(600), calendarID: "new")]
        let visible = MeetingFilter.events(events, now: now, calendar: calendar(), excludedCalendarIDs: ["holidays"])
        #expect(Set(visible.map(\.id)) == ["accepted", "tentative", "pending", "none", "new"])
        // EventKit maps organizer/no-attendee events to .none.
        #expect(visible.contains { $0.myStatus == CalendarEvent.AttendanceStatus.none })
    }

    @Test func allDaySplitAndNextUpScenarios() {
        let now = date("2026-10-20T10:00:00Z")
        let ongoing = event("ongoing", "2026-10-20T09:50:00Z", "2026-10-20T10:20:00Z")
        let future = (1...5).map {
            CalendarEvent(id: "next\($0)", title: "Next", start: now.addingTimeInterval(Double($0) * 3600),
                          end: now.addingTimeInterval(Double($0) * 3600 + 1800), calendarID: "work")
        }
        let holiday = CalendarEvent(id: "holiday", title: "Holiday", start: date("2026-10-20T00:00:00Z"),
                                    end: date("2026-10-22T00:00:00Z"), isAllDay: true, calendarID: "holidays")
        let tomorrow = event("tomorrow", "2026-10-21T09:00:00Z", "2026-10-21T10:00:00Z")
        let tomorrowLater = event("later", "2026-10-21T11:00:00Z", "2026-10-21T12:00:00Z")
        let events = [holiday, tomorrowLater, tomorrow] + future.reversed() + [ongoing]
        #expect(MeetingFilter.nextUp(events, now: now, calendar: calendar()).map(\.id) == ["ongoing", "next1", "next2"])
        let days = MeetingFilter.days(events, now: now, calendar: calendar())
        #expect(days.count == 2)
        #expect(days[0].allDay.map(\.id) == ["holiday"])
        #expect(days[1].allDay.map(\.id) == ["holiday"])
        #expect(days[0].timed.first?.id == "ongoing")
        #expect(days[1].timed.map(\.id) == ["tomorrow", "later"])
        #expect(MeetingFilter.nextUp([holiday, tomorrowLater, tomorrow], now: now, calendar: calendar()).map(\.id) == ["tomorrow"])
        #expect(MeetingFilter.nextUp([holiday], now: now, calendar: calendar()).isEmpty)
        #expect(MeetingFilter.nextUp([], now: now, calendar: calendar()).isEmpty)
    }

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        return cal
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func event(_ id: String, _ start: String, _ end: String) -> CalendarEvent {
        CalendarEvent(id: id, title: id, start: date(start), end: date(end), calendarID: "work")
    }
}

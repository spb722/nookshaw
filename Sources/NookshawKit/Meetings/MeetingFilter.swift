import Foundation

public enum MeetingFilter {
    public struct Day: Equatable, Sendable {
        public let date: Date
        public let allDay: [CalendarEvent]
        public let timed: [CalendarEvent]
    }

    public static func window(now: Date, calendar: Calendar) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 2, to: today)!
        return DateInterval(start: now, end: end)
    }

    public static func events(_ events: [CalendarEvent], now: Date, calendar: Calendar,
                              excludedCalendarIDs: Set<String> = []) -> [CalendarEvent] {
        let end = window(now: now, calendar: calendar).end
        return events.filter {
            $0.end > now && $0.end > $0.start && $0.start < end && !$0.isCancelled &&
            $0.myStatus != .declined && !excludedCalendarIDs.contains($0.calendarID)
        }.sorted(by: ordered)
    }

    public static func days(_ events: [CalendarEvent], now: Date, calendar: Calendar,
                            excludedCalendarIDs: Set<String> = []) -> [Day] {
        let filtered = self.events(events, now: now, calendar: calendar, excludedCalendarIDs: excludedCalendarIDs)
        let today = calendar.startOfDay(for: now)
        return (0...1).map { offset in
            let start = calendar.date(byAdding: .day, value: offset, to: today)!
            let end = calendar.date(byAdding: .day, value: 1, to: start)!
            // Spanning events appear on each day they overlap, including overnight meetings.
            let overlapping = filtered.filter { $0.start < end && $0.end > start }
            return Day(date: start, allDay: overlapping.filter(\.isAllDay), timed: overlapping.filter { !$0.isAllDay })
        }
    }

    public static func nextUp(_ events: [CalendarEvent], now: Date, calendar: Calendar,
                              excludedCalendarIDs: Set<String> = []) -> [CalendarEvent] {
        let timed = self.events(events, now: now, calendar: calendar, excludedCalendarIDs: excludedCalendarIDs)
            .filter { !$0.isAllDay }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let today = timed.filter { $0.start < tomorrow }.sorted {
            let a = $0.start <= now, b = $1.start <= now
            return a != b ? a : ordered($0, $1)
        }
        if !today.isEmpty { return Array(today.prefix(3)) }
        return Array(timed.prefix(1))
    }

    private static func ordered(_ a: CalendarEvent, _ b: CalendarEvent) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.occurrenceID != b.occurrenceID { return a.occurrenceID < b.occurrenceID }
        return a.calendarID < b.calendarID
    }
}

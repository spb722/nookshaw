import Foundation

public struct ReminderCandidate: Equatable, Sendable {
    public let event: CalendarEvent
    public let hasLink: Bool
    public var id: String { event.occurrenceID }
    public var title: String { event.title }
    public var start: Date { event.start }
    public var isAllDay: Bool { event.isAllDay }
    public var status: CalendarEvent.AttendanceStatus { event.myStatus }
    public var isCancelled: Bool { event.isCancelled }
    /// Design §3: occurrence id plus start in epoch seconds, so a moved meeting gets a fresh key. The occurrence id
    /// already ends in the start, so the start appears twice; kept as is, so ledgers already saved still match.
    public var deliveryKey: String { id + "|" + String(Int(start.timeIntervalSince1970.rounded(.down))) }

    public init(event: CalendarEvent) {
        self.event = event
        self.hasLink = event.meetingLink != nil
    }
}

public enum ReminderPlanner {
    /// How late an "at start time" (zero lead) reminder may still go out. Its timer is aimed at the start and fires a
    /// little after it, so without this it would never be due; a wake from sleep later than this still gets none.
    public static let atStartGrace: TimeInterval = 10

    public struct Plan: Equatable, Sendable {
        public let due: [ReminderCandidate]
        public let nextWake: Date?
        public let countdown: ReminderCandidate?
    }

    /// Exclusions use the same ids as MeetingFilter. Rebuild this list whenever calendar data changes.
    public static func candidates(from events: [CalendarEvent], excludedCalendarIDs: Set<String> = []) -> [ReminderCandidate] {
        events.filter { !excludedCalendarIDs.contains($0.calendarID) }.map(ReminderCandidate.init(event:))
    }

    /// All durations are seconds. timeZone is explicit but intentionally does not affect absolute deadlines.
    /// The caller records due keys only after delivery, then replans with the updated ledger.
    public static func plan(candidates: [ReminderCandidate], now: Date, leadTime: TimeInterval = 60,
                            remindersOn: Bool = true, countdownOn: Bool = false, countdownWindow: TimeInterval = 900,
                            alreadyDelivered: Set<String> = [], timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) -> Plan {
        let lead = leadTime.isFinite ? max(0, leadTime) : 60
        let window = countdownWindow.isFinite ? max(0, countdownWindow) : 900
        var seen = Set<String>()
        let eligible = candidates.filter {
            $0.event.qualifiesForReminder && seen.insert($0.deliveryKey).inserted
        }.sorted {
            $0.start == $1.start ? $0.deliveryKey < $1.deliveryKey : $0.start < $1.start
        }
        var due: [ReminderCandidate] = []
        var wakes: [Date] = []
        if remindersOn {
            for candidate in eligible where !alreadyDelivered.contains(candidate.deliveryKey) {
                let reminder = candidate.start.addingTimeInterval(-lead)
                // A zero lead is due from the start until `atStartGrace` after it; other leads only before the start.
                if reminder <= now && (now < candidate.start
                                       || (lead == 0 && now < candidate.start.addingTimeInterval(atStartGrace))) {
                    due.append(candidate)
                } else if reminder > now {
                    wakes.append(reminder)
                }
            }
        }
        var countdown: ReminderCandidate?
        if countdownOn, window > 0, let next = eligible.first(where: { $0.start > now }) {
            let appearance = next.start.addingTimeInterval(-window)
            if appearance > now {
                wakes.append(appearance)
            } else {
                countdown = next
                // Tick at actual text changes (start-relative minutes), and exactly at start to clear it.
                let minutes = ceil(next.start.timeIntervalSince(now) / 60)
                wakes.append(next.start.addingTimeInterval(-max(0, minutes - 1) * 60))
            }
        }
        return Plan(due: due, nextWake: wakes.filter { $0 > now }.min(), countdown: countdown)
    }

    /// Ledger values are occurrence start dates, not delivery dates. Keep the exact two-day boundary.
    public static func pruneLedger(_ ledger: [String: Date], now: Date) -> [String: Date] {
        let cutoff = now.addingTimeInterval(-2 * 24 * 60 * 60)
        return ledger.filter { $0.value >= cutoff }
    }
}

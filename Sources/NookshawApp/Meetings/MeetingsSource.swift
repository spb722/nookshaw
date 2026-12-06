import AppKit
import NookshawKit
import EventKit
import Observation
import SwiftUI

/// Where calendar access stands, from EventKit's status (or `-debugMeetingsAccess`).
enum MeetingsAccess: String, CaseIterable {
    case granted, notDetermined, denied, restricted, writeOnly

    init(_ status: EKAuthorizationStatus) {
        switch status {
        case .fullAccess: self = .granted
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .writeOnly: self = .writeOnly
        default: self = .denied
        }
    }

    /// What Settings and the Meetings view say about it.
    var label: String {
        switch self {
        case .granted: "Allowed"
        case .notDetermined: "Not asked yet"
        case .denied: "Off in System Settings"
        case .restricted: "Not allowed on this Mac"
        case .writeOnly: "Can add events only"
        }
    }
}

/// One of the Mac's event calendars, for the Settings checklist and the colour dots.
nonisolated struct MeetingCalendar: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// The account it belongs to ("Google", "iCloud", "Exchange", "On My Mac"…), as Calendar.app groups them.
    let account: String
    let color: Color
}

/// The clock and time zone meetings are filtered and labelled by: the Mac's, unless a debug run fixes them
/// (`-debugNow`, `-debugTimeZone`) so its output is the same every time.
enum MeetingsClock {
    static var fixedNow: Date?
    static var timeZone: TimeZone?

    static func now() -> Date { fixedNow ?? Date() }

    static var calendar: Calendar {
        var calendar = Calendar.autoupdatingCurrent
        if let timeZone { calendar.timeZone = timeZone }
        return calendar
    }
}

/// The Mac's calendars, read with EventKit, only while the feature is on. Off, it holds no event store and no
/// observers, and calendar access is never asked for; on, it reads the rest of today and tomorrow when the calendar
/// database, the day, the time zone or the calendar choices change, or the Mac wakes. Never on a timer.
///
/// Meetings are kept in memory only: never written to disk, and the log gets counts and timings, nothing else.
@Observable
final class MeetingsSource {
    /// Nil while the feature is off.
    private(set) var access: MeetingsAccess?
    /// The last read, unfiltered by time (`MeetingFilter` does that when the menu opens or the view ticks).
    private(set) var events: [CalendarEvent] = []
    private(set) var calendars: [MeetingCalendar] = []
    /// Goes up with every read that's published, and on turning off: the "meetings changed" signal.
    private(set) var revision = 0
    /// `events` came from a read of the calendars with access granted, not from turning off, losing access, or
    /// launch before the first read finishes (when an empty list says nothing about which meetings are gone).
    @ObservationIgnored private(set) var hasRead = false
    /// The calendars left out, asked for at each read.
    @ObservationIgnored var excluded: () -> Set<String> = { [] }
    /// Called after `revision` goes up.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var store: EKEventStore?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var pendingChange: Task<Void, Never>?
    /// Bumped by each read and by turning off, so a read that finishes late is dropped.
    @ObservationIgnored private var generation = 0
    /// Debug runs: fake events instead of EventKit (`-debugMeetings`), a forced access state (`-debugMeetingsAccess`).
    @ObservationIgnored private let fixture: [CalendarEvent]?
    @ObservationIgnored private let forcedAccess: MeetingsAccess?

    init(fixture: [CalendarEvent]? = nil, forcedAccess: MeetingsAccess? = nil) {
        self.fixture = fixture
        self.forcedAccess = forcedAccess
    }

    var isOn: Bool { access != nil }

    /// Turns calendar reading on. `asking`: the user just turned the feature on (or pressed Allow), so an undecided
    /// permission is asked for now; at launch it isn't (the menu and Settings offer it instead).
    func enable(asking: Bool) {
        guard access == nil else {
            if asking { requestAccess() }
            return
        }
        if fixture != nil || forcedAccess != nil {
            // Debug runs never create an event store, so they can't bring up the permission prompt.
            access = forcedAccess ?? .granted
            log("meetings: on (debug: \(fixture.map { "\($0.count) fixture events" } ?? "no events"), "
                + "access \(access!.rawValue))")
        } else {
            store = EKEventStore()
            access = MeetingsAccess(EKEventStore.authorizationStatus(for: .event))
            log("meetings: on, calendar access \(access!.rawValue)")
        }
        installObservers()
        if access == .notDetermined, asking {
            requestAccess()
        } else {
            refresh("turned on")
        }
    }

    /// Turns it all off: observers removed, the store and the meetings dropped.
    func disable() {
        guard access != nil else { return }
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        pendingChange?.cancel()
        pendingChange = nil
        generation += 1
        store = nil
        access = nil
        publish([], calendars: [])
        log("meetings: off, observers removed, meetings cleared")
    }

    /// The system prompt, when access was never decided (otherwise only System Settings can change it).
    func requestAccess() {
        guard let store, access == .notDetermined else { return }
        log("meetings: asking for calendar access")
        store.requestFullAccessToEvents { [weak self] _, _ in
            Task { @MainActor in self?.recheck("permission answered") }
        }
    }

    /// Access may have changed in System Settings: a cheap status call, on app activation and when the menu opens.
    func recheck(_ reason: String) {
        guard store != nil, let before = access else { return }
        let now = MeetingsAccess(EKEventStore.authorizationStatus(for: .event))
        guard now != before else { return }
        log("meetings: calendar access \(before.rawValue) → \(now.rawValue) (\(reason))")
        access = now
        if now == .granted {
            // A store made before access was granted may not see the calendars until it's made again.
            store = EKEventStore()
            refresh(reason)
        } else {
            generation += 1
            publish([], calendars: [])
        }
    }

    /// Reads the rest of today and tomorrow from the chosen calendars, off the main thread, and publishes it.
    func refresh(_ reason: String) {
        guard access == .granted else { return }
        generation += 1
        if let fixture {
            let calendars = Self.fixtureCalendars(fixture)
            let excluded = excluded()
            let events = fixture.filter { !excluded.contains($0.calendarID) }
            let delay = UserDefaults.standard.double(forKey: "debugMeetingsReadDelay")
            guard delay > 0 else {
                log("meetings: read \(events.count) events from \(calendars.count(where: { !excluded.contains($0.id) })) "
                    + "calendars (fixture, \(reason))")
                return publish(events, calendars: calendars, read: true)
            }
            // As late as an EventKit read can be, so what runs before the first read shows in debug runs too.
            let generation = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.generation == generation, self.access == .granted else { return }
                log("meetings: read \(events.count) events (fixture, \(reason), \(delay) s late)")
                self.publish(events, calendars: calendars, read: true)
            }
            return
        }
        guard let store else { return }
        let generation = generation
        let window = MeetingFilter.window(now: MeetingsClock.now(), calendar: MeetingsClock.calendar)
        let reader = EventReader(store: store, excluded: excluded())
        let started = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (events, calendars) = reader.read(window)
            Task { @MainActor in
                guard let self, self.generation == generation, self.access == .granted else { return }
                log("meetings: read \(events.count) events from \(calendars.count) calendars in "
                    + "\(ms(since: started)) (\(reason))")
                self.publish(events, calendars: calendars, read: true)
            }
        }
    }

    private func publish(_ events: [CalendarEvent], calendars: [MeetingCalendar], read: Bool = false) {
        hasRead = read
        self.events = events
        self.calendars = calendars
        revision += 1
        onChange()
    }

    // MARK: Observers

    private enum Trigger: String {
        case calendarChanged = "calendar changed", dayChanged = "day changed", woke = "Mac woke"
        case timeZoneChanged = "time zone changed", activated = "app activated"
    }

    private func installObservers() {
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        let triggers: [(NotificationCenter, Notification.Name, Trigger)] = [
            (center, .EKEventStoreChanged, .calendarChanged),
            (center, .NSCalendarDayChanged, .dayChanged),
            (workspace, NSWorkspace.didWakeNotification, .woke),
            (center, .NSSystemTimeZoneDidChange, .timeZoneChanged),
            (center, NSApplication.didBecomeActiveNotification, .activated),
        ]
        for (notifications, name, trigger) in triggers {
            observers.append((notifications, notifications.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.fired(trigger) }
            }))
        }
        log("meetings: watching for calendar, day, wake, time zone and activation changes")
    }

    private func fired(_ trigger: Trigger) {
        switch trigger {
        case .activated:
            recheck(trigger.rawValue)
        case .calendarChanged:
            // It comes in bursts while an account syncs: one read a second after the last of them.
            pendingChange?.cancel()
            pendingChange = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.refresh(trigger.rawValue)
            }
        default:
            refresh(trigger.rawValue)
        }
    }

    /// Fixture calendars are named by their ids, "<account>/<calendar>" ("Google/Work"), and coloured in order.
    static func fixtureCalendars(_ events: [CalendarEvent]) -> [MeetingCalendar] {
        let palette: [Color] = [.blue, .orange, .green, .purple, .red, .teal, .pink, .yellow]
        return Set(events.map(\.calendarID)).sorted().enumerated().map { index, id in
            let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
            return MeetingCalendar(id: id, title: parts.last ?? id, account: parts.count > 1 ? parts[0] : "On My Mac",
                                   color: palette[index % palette.count])
        }
    }
}

/// One read of the event store, on a background queue. EventKit's fetches are synchronous, and the store may be used
/// from any thread.
private nonisolated final class EventReader: @unchecked Sendable {
    private let store: EKEventStore
    private let excluded: Set<String>

    init(store: EKEventStore, excluded: Set<String>) {
        self.store = store
        self.excluded = excluded
    }

    func read(_ window: DateInterval) -> ([CalendarEvent], [MeetingCalendar]) {
        let all = store.calendars(for: .event)
        let calendars = all.map {
            MeetingCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "Other",
                            color: Color(cgColor: $0.cgColor))
        }
        let chosen = all.filter { !excluded.contains($0.calendarIdentifier) }
        // No calendars would mean all of them to EventKit.
        guard !chosen.isEmpty else { return ([], calendars) }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: chosen)
        return (store.events(matching: predicate).map(Self.event), calendars)
    }

    static func event(_ event: EKEvent) -> CalendarEvent {
        let attendees = event.attendees ?? []
        let me = attendees.first(where: \.isCurrentUser)
        let status: CalendarEvent.AttendanceStatus
        if event.organizer?.isCurrentUser == true {
            status = .accepted
        } else if let me {
            switch me.participantStatus {
            case .accepted, .completed: status = .accepted
            case .tentative: status = .tentative
            case .declined: status = .declined
            default: status = .pending
            }
        } else {
            status = .none
        }
        return CalendarEvent(
            id: event.eventIdentifier ?? event.calendarItemIdentifier,
            title: event.title ?? "",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarID: event.calendar?.calendarIdentifier ?? "",
            isCancelled: event.status == .canceled,
            myStatus: status,
            url: event.url,
            location: event.location,
            notes: event.notes,
            attendeeNames: attendees.filter { !$0.isCurrentUser }.compactMap {
                $0.name ?? ($0.url as NSURL).resourceSpecifier
            })
    }
}

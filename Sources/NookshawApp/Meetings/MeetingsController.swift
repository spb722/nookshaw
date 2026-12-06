import AppKit
import NookshawKit
import Observation

/// The Meetings feature in the app: the switch, the calendar choices, the menu's "Next up" section, the Meetings view
/// and Join. Off by default; while off, `source` holds no event store and nothing runs.
///
/// What other features use (meeting prep and reminders build on it):
/// - `upcoming`: the meetings to consider now (today's rest and tomorrow, declined, cancelled and unchecked
///   calendars left out, all-day events included), computed for the current time each time it's read;
/// - `onChange(_:)`: called after every read of the calendars, and when the feature or its calendar choices change;
/// - `event(occurrenceID:)`, `join(_:)` (the one Join action), and `showDetails(_:)`, which opens a meeting's details:
///   the Meetings view with it highlighted, unless `detailsOpener` is set to open something else.
@Observable
final class MeetingsController {
    private(set) var enabled: Bool
    private(set) var excluded: Set<String>
    /// The time the Meetings view shows meetings for, moved on by its minute tick.
    private(set) var now: Date
    /// The meeting `showDetails` asked for, highlighted in the view.
    private(set) var highlighted: String?
    let source: MeetingsSource
    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored private(set) lazy var window = MeetingsWindowController(app: app, meetings: self)
    /// Opens a meeting's details instead of the Meetings view (meeting prep sets it).
    @ObservationIgnored var detailsOpener: ((CalendarEvent) -> Void)?
    @ObservationIgnored private var changeHandlers: [() -> Void] = []
    @ObservationIgnored private var tick: Timer?

    init(app: AppController, settings: MeetingsSettings, debug: MeetingsDebug = .load()) {
        self.app = app
        // A fixture stands for the user's calendars with the feature on.
        enabled = settings.enabled || debug.fixture != nil
        excluded = settings.excludedCalendars
        now = MeetingsClock.now()
        source = MeetingsSource(fixture: debug.fixture, forcedAccess: debug.access)
        source.excluded = { [unowned self] in excluded }
        source.onChange = { [unowned self] in changed() }
    }

    /// At launch: reads the calendars if the feature is on (an undecided permission waits for the user to ask).
    func start() {
        if enabled { source.enable(asking: false) } else { log("meetings: off") }
    }

    // MARK: For other features

    var upcoming: [CalendarEvent] {
        guard enabled, source.access == .granted else { return [] }
        return MeetingFilter.events(source.events, now: MeetingsClock.now(), calendar: MeetingsClock.calendar,
                                    excludedCalendarIDs: excluded)
    }

    /// `upcoming` is what the calendars hold now, not empty only because the feature is off, access is missing or the
    /// first read hasn't finished: so a meeting missing from it is really gone.
    var hasRead: Bool { enabled && source.access == .granted && source.hasRead }

    func onChange(_ handler: @escaping () -> Void) {
        changeHandlers.append(handler)
    }

    func event(occurrenceID: String) -> CalendarEvent? {
        source.events.first { $0.occurrenceID == occurrenceID }
    }

    func join(_ event: CalendarEvent) {
        guard let link = event.meetingLink else { return }
        MeetingJoin.open(link)
    }

    func showDetails(_ event: CalendarEvent) {
        if let detailsOpener { return detailsOpener(event) }
        highlighted = event.occurrenceID
        window.show()
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        MeetingsSettings.save(enabled: on)
        enabled = on
        if on {
            source.enable(asking: true)
        } else {
            source.disable()
            highlighted = nil
        }
        updateTick()
    }

    /// Checks or unchecks a calendar: its meetings go or come back in the menu and the view at once (they're
    /// filtered in memory), and a read follows so the next one asks only for the chosen calendars.
    func setCalendar(_ id: String, included: Bool) {
        guard included == excluded.contains(id) else { return }
        if included { excluded.remove(id) } else { excluded.insert(id) }
        MeetingsSettings.save(excludedCalendars: excluded)
        log("meetings: calendar choices changed, \(excluded.count) left out")
        source.refresh("calendar choices changed")
        notify()
    }

    /// The access button: the system prompt when never asked, else the Calendars page of Privacy & Security.
    func fixAccess() {
        if source.access == .notDetermined { return source.requestAccess() }
        MeetingJoin.openSystemSettings()
    }

    // MARK: What the menu and the view show

    func days(now: Date) -> [MeetingFilter.Day] {
        MeetingFilter.days(source.events, now: now, calendar: MeetingsClock.calendar, excludedCalendarIDs: excluded)
    }

    func nextUp(now: Date) -> [CalendarEvent] {
        MeetingFilter.nextUp(source.events, now: now, calendar: MeetingsClock.calendar, excludedCalendarIDs: excluded)
    }

    func calendar(_ id: String) -> MeetingCalendar? {
        source.calendars.first { $0.id == id }
    }

    // MARK: The minute tick

    /// The Meetings view opened or closed.
    func windowChanged() {
        if !window.isOpen { highlighted = nil }
        updateTick()
    }

    /// Once a minute, on the minute, while the view is open and the feature on: "in 5 min", "Now" and ended meetings
    /// leaving are worked out again from the meetings in memory. The calendars aren't read again.
    private func updateTick() {
        let wanted = enabled && window.isOpen
        if wanted, tick == nil {
            now = MeetingsClock.now()
            let next = Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
            let timer = Timer(fire: next, interval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.ticked() }
            }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            tick = timer
            log("meetings: minute tick on")
        } else if !wanted, let tick {
            tick.invalidate()
            self.tick = nil
            log("meetings: minute tick off")
        }
    }

    private func ticked() {
        now = MeetingsClock.now()
        log("meetings: tick, \(days(now: now).reduce(0) { $0 + $1.timed.count }) timed meetings shown")
    }

    private func changed() {
        now = MeetingsClock.now()
        notify()
    }

    private func notify() {
        for handler in changeHandlers { handler() }
    }
}

/// Opens a meeting link the way the spec asks: Zoom in its app when the app is there and the link has a meeting ID,
/// everything else in the default browser. Only http(s) links and the Zoom link built here are ever opened.
enum MeetingJoin {
    /// Debug runs say how it would open, and don't: every `-debugOffscreen` run (so `nook join`, a reminder's or the
    /// menu's Join never bring a real app forward), `-debugOpen dry`, and `-debugJoin dry`.
    static var dryRun = AppController.offscreen || UserDefaults.standard.string(forKey: "debugOpen") == "dry"
    static let calendarPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!

    static var zoomAppInstalled: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "zoommtg://zoom.us/join")!) != nil
    }

    static func open(_ link: MeetingLink) {
        let url = link.openURL(zoomAppAvailable: zoomAppInstalled)
        guard link.isSafeToOpen(url) else { return log("meetings: join refused, not a link Nookshaw opens") }
        let dry = dryRun || Opener.dryRun
        log("meetings: join \(link.provider.rawValue) in \(url.scheme == "zoommtg" ? "the Zoom app" : "the browser")"
            + (dry ? " (dry run)" : ""))
        if !dry { NSWorkspace.shared.open(url) }
    }

    static func openSystemSettings() {
        let dry = dryRun || Opener.dryRun
        log("meetings: opening Privacy & Security → Calendars" + (dry ? " (dry run)" : ""))
        if !dry { NSWorkspace.shared.open(calendarPrivacy) }
    }
}

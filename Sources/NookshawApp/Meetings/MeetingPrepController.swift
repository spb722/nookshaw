import AppKit
import NookshawKit
import Observation
import SwiftUI

/// Meeting reminders, the menu-bar countdown and meeting prep, on top of the Meetings feature (`MeetingsController`).
///
/// One timer at most, aimed at the next moment something changes (`ReminderPlanner`'s `nextWake`: a reminder due, the
/// countdown appearing or its minute changing), and re-planned when the calendar, the settings, the clock or the time
/// zone change or the Mac wakes. No polling: with nothing near, no timer runs. Reminders are posted the moment they're
/// due, once per meeting occurrence and start (`ReminderLedger`), and a meeting that has started gets none.
///
/// Prep (the meeting's related files) runs only when its details open: from a reminder click, the menu, or the
/// Meetings feature's `showDetails`. Never in the background.
@Observable
final class MeetingPrepController {
    private(set) var settings: ReminderSettings
    private(set) var permission = ReminderPermission.unknown
    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored let meetings: MeetingsController
    @ObservationIgnored let notifications = ReminderNotifications()
    @ObservationIgnored private(set) lazy var details = MeetingPrepWindowController(prep: self)
    @ObservationIgnored private var ledger: [String: Date]
    @ObservationIgnored private var timer: Timer?
    /// Delivered reminders taken back this session (their meeting was cancelled or declined), so it's said once.
    @ObservationIgnored private var withdrawn: Set<String> = []
    /// Reminders already delivered (before a relaunch, say) that would be due now: logged once each.
    @ObservationIgnored private var toldAgain: Set<String> = []
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The countdown text in the menu bar, if any.
    @ObservationIgnored private(set) var countdown: String?

    init(app: AppController, meetings: MeetingsController, settings: ReminderSettings = .load()) {
        self.app = app
        self.meetings = meetings
        self.settings = settings
        ledger = ReminderLedger.load()
    }

    func start() {
        meetings.detailsOpener = { [unowned self] in openDetails($0, from: "meetings") }
        meetings.onChange { [unowned self] in replan("calendar changed") }
        app.featureWindowsOpen.append { [weak self] in self?.details.isVisible == true }
        MeetingsSettingsView.extraSections.append { [unowned self] in AnyView(MeetingPrepSettingsSections(prep: self)) }
        notifications.onResponse = { [unowned self] id, join in respond(to: id, join: join) }
        if settings.remindersOn { notifications.prepare() }
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        for (notifications, name, why) in [(workspace, NSWorkspace.didWakeNotification, "woke"),
                                           (center, Notification.Name.NSSystemClockDidChange, "clock changed"),
                                           (center, Notification.Name.NSSystemTimeZoneDidChange, "time zone changed")] {
            observers.append((notifications, notifications.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.replan(why) }
            }))
        }
        log("reminders: settings: reminders \(settings.remindersOn ? "on" : "off"), lead \(Int(settings.lead)) s, "
            + "countdown \(settings.countdownOn ? "on" : "off") (\(settings.countdownWindow) min), "
            + "attendee names \(settings.prepAttendees ? "on" : "off")")
        replan("launch")
    }

    // MARK: Planning

    /// Works out what's due now and when to look again, posts what's due, shows the countdown and sets the one timer.
    func replan(_ reason: String) {
        timer?.invalidate()
        timer = nil
        let now = MeetingsClock.now()
        ledger = ReminderPlanner.pruneLedger(ledger, now: now)
        let upcoming = meetings.upcoming
        let candidates = ReminderPlanner.candidates(from: upcoming)
        let plan = ReminderPlanner.plan(candidates: candidates, now: now, leadTime: settings.lead,
                                        remindersOn: settings.remindersOn, countdownOn: settings.countdownOn,
                                        countdownWindow: TimeInterval(settings.countdownWindow * 60),
                                        alreadyDelivered: Set(ledger.keys))
        if settings.remindersOn {
            let again = ReminderPlanner.plan(candidates: candidates, now: now, leadTime: settings.lead,
                                             alreadyDelivered: []).due.filter { ledger[$0.deliveryKey] != nil }
            for candidate in again where toldAgain.insert(candidate.deliveryKey).inserted { log("reminders: already delivered \(describe(candidate)), not again") }
        }
        for candidate in plan.due { remind(candidate) }
        // Only against a real read: at launch, before the first read, or with access lost, every meeting looks gone.
        if meetings.hasRead {
            withdrawGone(qualifying: Set(candidates.filter(\.event.qualifiesForReminder).map(\.deliveryKey)), now: now)
        }
        if let next = plan.countdown {
            showCountdown(title: next.title, start: next.start, now: now)
        } else {
            showCountdown(nil)
        }

        var line = "reminders: \(reason): \(candidates.filter(\.event.qualifiesForReminder).count) meetings to remind of"
            + (settings.remindersOn ? "" : " (reminders off)") + ", \(plan.due.count) due"
        if let wake = plan.nextWake {
            line += ", next wake \(Self.stamp(wake)) (in \(Int(wake.timeIntervalSince(now).rounded())) s)"
            if MeetingsClock.fixedNow != nil {
                // The debug clock stands still, so a timer would only find the same moment again.
                line += ", not armed (fixed -debugNow clock)"
            } else {
                arm(at: wake)
            }
        } else {
            line += ", no wake planned"
        }
        log(line)
    }

    /// The run loop may not keep to the deadline across sleep: the wake replan (`didWakeNotification`) covers that.
    private func arm(at date: Date) {
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.replan("timer")
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Posts one reminder unless the ledger has it, and records it (the planner's due ones, and `-debugRemind`).
    func remind(_ candidate: ReminderCandidate) {
        guard ledger[candidate.deliveryKey] == nil else {
            return log("reminders: already delivered \(describe(candidate)), not again")
        }
        notifications.prepare()
        notifications.post(candidate, lead: settings.lead)
        ledger[candidate.deliveryKey] = candidate.start
        ReminderLedger.save(ledger)
    }

    /// Reminders delivered for meetings that haven't started and no longer qualify (cancelled, declined, deleted, or
    /// moved: a moved one has a new key) come out of Notification Center.
    private func withdrawGone(qualifying: Set<String>, now: Date) {
        let gone = ledger.filter { $0.value > now && !qualifying.contains($0.key) && !withdrawn.contains($0.key) }
            .map(\.key)
        withdrawn.formUnion(gone)
        notifications.withdraw(gone, why: "meeting moved, cancelled or declined")
    }

    /// "Standup" for fixtures, else just that it's a meeting (real meetings are never logged).
    private func describe(_ candidate: ReminderCandidate) -> String {
        ReminderNotifications.fixture ? "“\(candidate.title)” (\(candidate.deliveryKey))" : "a meeting"
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }

    // MARK: Countdown

    /// The countdown's room in the menu bar (the mock's 200-point pill): a longer title is cut, never the time.
    private static let countdownWidth: CGFloat = 200

    /// "Standup · 5 min" next to the menu-bar icon (D8), laid out by `CountdownText.layout` in the menu bar's font so a
    /// long title ends in "…" and the time stays whole. Nothing once the meeting has started.
    func showCountdown(title: String, start: Date, now: Date) {
        let remaining = start.timeIntervalSince(now)
        guard remaining > 0, remaining.isFinite else { return showCountdown(nil) }
        let minutes = String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), ceil(remaining / 60))
        let font = NSFont.menuBarFont(ofSize: 0)
        let text = CountdownText.layout(title: title, time: "\(minutes) min", maxWidth: Double(Self.countdownWidth)) {
            Double(($0 as NSString).size(withAttributes: [.font: font]).width)
        }
        showCountdown(text.isEmpty ? nil : text)
    }

    /// The laid-out text next to the icon, or the icon alone. Only the button's title: the icon (progress, paused, an
    /// update's dot) stays `StatusMenuController`'s, which never touches the title.
    private func showCountdown(_ text: String?) {
        guard text != countdown, let button = app.statusMenu.button else { return }
        countdown = text
        // Already fitted, so it never wraps or truncates again; the label color follows the menu bar's appearance.
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        button.attributedTitle = NSAttributedString(string: text.map { " " + $0 } ?? "", attributes: [
            .font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        button.imagePosition = text == nil ? .imageOnly : .imageLeading
        if let text {
            log("countdown: " + (ReminderNotifications.fixture ? "“\(text)”" : "shown"))
        } else {
            log("countdown: cleared")
        }
    }

    // MARK: Settings

    func update(_ change: (inout ReminderSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        let old = settings
        settings = new
        new.save()
        if new.remindersOn != old.remindersOn {
            if new.remindersOn {
                notifications.prepare()
                notifications.requestPermission { [weak self] in
                    self?.permission = $0
                    log("reminders: permission \($0)")
                }
            } else {
                // Turned off: nothing further, and nothing left waiting in Notification Center.
                let now = MeetingsClock.now()
                notifications.withdraw(ledger.filter { $0.value > now }.map(\.key), why: "reminders turned off")
            }
        }
        replan("settings changed")
    }

    /// The Meetings tab opened: what macOS allows now (no prompt).
    func checkPermission() {
        guard settings.remindersOn else { return }
        notifications.checkPermission { [weak self] in self?.permission = $0 }
    }

    // MARK: Details and prep

    func openDetails(_ event: CalendarEvent, from source: String) {
        log("prep: details opened from \(source)")
        details.show(event)
    }

    /// A click on a reminder: Join opens the link as the Meetings feature joins; the body opens the details.
    func respond(to occurrenceID: String, join: Bool) {
        guard let event = meetings.event(occurrenceID: occurrenceID) else {
            return log("reminders: clicked, but the meeting is no longer in the calendar")
        }
        log("reminders: clicked \(join ? "Join" : "the reminder")")
        if join { meetings.join(event) } else { openDetails(event, from: "reminder") }
    }
}

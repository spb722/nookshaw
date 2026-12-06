import AppKit
import NookshawKit
import UserNotifications

/// What macOS lets Nookshaw do with notifications, as the Meetings settings show it.
enum ReminderPermission: Equatable {
    case unknown, notAsked, allowed, blocked
}

/// Meeting reminders through Notification Center: the permission (asked only when the user turns reminders on), the
/// two categories (`meetingJoin` has a Join button, `meeting` none), posting a reminder at once (the app's own timer
/// decides when, see `MeetingPrepController`), withdrawing them, and what a click on one does.
///
/// Debug runs never touch Notification Center: offscreen (`-debugOffscreen`), or a bare binary with no bundle (where
/// `UNUserNotificationCenter` can't be used at all), they log what they would post or ask instead. Meeting titles are
/// logged only for `-debugMeetings` fixtures; real meetings never reach the log.
final class ReminderNotifications: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let joinAction = "join"
    nonisolated static let occurrenceKey = "occurrenceID"
    /// `-debugNotificationAuth allowed|blocked|notAsked`: the permission a debug run pretends to have.
    private static let debugPermission = UserDefaults.standard.string(forKey: "debugNotificationAuth")

    /// Notification Center may be used: a real bundled run, not offscreen.
    static var live: Bool { Bundle.main.bundleIdentifier != nil && !AppController.offscreen }
    /// Fixture meetings: made up, so their titles may be logged.
    static var fixture: Bool { UserDefaults.standard.string(forKey: "debugMeetings") != nil }

    /// A click on a reminder: Join, or the body (open the meeting's details).
    var onResponse: (_ occurrenceID: String, _ join: Bool) -> Void = { _, _ in }
    private var setUp = false

    /// Becomes the delegate and registers the categories, so clicks on reminders reach Nookshaw. Only once reminders are
    /// on: neither asks for permission.
    func prepare() {
        guard !setUp else { return }
        setUp = true
        guard Self.live else { return log("reminders: debug run, Notification Center not used") }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Not `.foreground`: Join opens the browser or Zoom, so Nookshaw needn't come forward first.
        let join = UNNotificationAction(identifier: Self.joinAction, title: "Join", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "meeting", actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: "meetingJoin", actions: [join], intentIdentifiers: []),
        ])
    }

    /// The system prompt the first time, then what was decided. Only from the user turning reminders on.
    func requestPermission(_ done: @escaping @MainActor (ReminderPermission) -> Void) {
        guard Self.live else {
            log("reminders: would ask for notification permission (debug run: not asked)")
            return done(Self.debugPermission.flatMap(Self.permission(named:)) ?? .notAsked)
        }
        log("reminders: asking for notification permission")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error { log("reminders: permission: \(error.localizedDescription)") }
            DispatchQueue.main.async { done(granted ? .allowed : .blocked) }
        }
    }

    /// What's allowed now, without asking.
    func checkPermission(_ done: @escaping @MainActor (ReminderPermission) -> Void) {
        guard Self.live else { return done(Self.debugPermission.flatMap(Self.permission(named:)) ?? .unknown) }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let permission: ReminderPermission = switch settings.authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .blocked
            default: .allowed
            }
            DispatchQueue.main.async { done(permission) }
        }
    }

    private static func permission(named name: String) -> ReminderPermission? {
        ["allowed": .allowed, "blocked": .blocked, "notAsked": .notAsked][name]
    }

    /// Posts the reminder now. The request id is the delivery key, so even a race shows one banner.
    func post(_ candidate: ReminderCandidate, lead: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = candidate.title.isEmpty ? "Meeting" : candidate.title
        content.body = lead == 0 ? "Starting now, at \(MeetingsView.time(candidate.start))"
            : "Starts at \(MeetingsView.time(candidate.start))"
        content.categoryIdentifier = candidate.hasLink ? "meetingJoin" : "meeting"
        content.userInfo = [Self.occurrenceKey: candidate.id]
        content.sound = .default
        guard Self.live else {
            let what = Self.fixture ? "“\(content.title)”, “\(content.body)”" : "(a real meeting: content not logged)"
            return log("reminders: would post \(what), category \(content.categoryIdentifier), "
                       + "id \(Self.fixture ? candidate.deliveryKey : "…") (debug run: not posted)")
        }
        let request = UNNotificationRequest(identifier: candidate.deliveryKey, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { log("reminders: can't post: \(error.localizedDescription)") }
        }
        log("reminders: posted one, category \(content.categoryIdentifier)")
    }

    /// Takes these reminders out of Notification Center (shown or still waiting).
    func withdraw(_ keys: [String], why: String) {
        guard !keys.isEmpty else { return }
        log("reminders: withdrew \(keys.count) (\(why))" + (Self.live ? "" : " (debug run: Notification Center not used)"))
        guard Self.live else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: keys)
        center.removeDeliveredNotifications(withIdentifiers: keys)
    }

    /// Opens Notification settings at Nookshaw's entry (dry run in debug runs).
    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? "com.spb722.Nookshaw"
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!
        let dry = !live || MeetingJoin.dryRun || Opener.dryRun
        log("reminders: opening System Settings → Notifications" + (dry ? " (dry run)" : ""))
        if !dry { NSWorkspace.shared.open(url) }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Shown as a banner even while Nookshaw is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo[Self.occurrenceKey] as? String
        let action = response.actionIdentifier
        completionHandler()
        guard let id, action == Self.joinAction || action == UNNotificationDefaultActionIdentifier else { return }
        DispatchQueue.main.async { [self] in onResponse(id, action == Self.joinAction) }
    }
}

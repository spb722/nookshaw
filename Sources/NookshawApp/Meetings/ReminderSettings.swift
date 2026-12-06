import Foundation

/// Meeting reminders', the countdown's and meeting prep's settings, read and saved through `AppSettings.defaults`, so
/// launch arguments override them (`-meetingRemindersOn YES`) and `-defaultsSuite` keeps test runs apart. All off by
/// default: until the user turns one on, nothing is planned, shown or asked for.
nonisolated struct ReminderSettings: Sendable, Equatable {
    var remindersOn: Bool
    /// Seconds before the start (0: at start time).
    var lead: TimeInterval
    var countdownOn: Bool
    /// Minutes before the start that the countdown appears.
    var countdownWindow: Int
    /// Attendee names go into the prep search text.
    var prepAttendees: Bool

    static let leadChoices: [TimeInterval] = [0, 60, 120, 300, 600, 900]
    static let windowChoices = [5, 10, 15, 30]

    static func load() -> ReminderSettings {
        let defaults = AppSettings.defaults
        return ReminderSettings(
            remindersOn: defaults.bool(forKey: "meetingRemindersOn"),
            lead: defaults.object(forKey: "meetingReminderLead") == nil ? 60 : max(0, defaults.double(forKey: "meetingReminderLead")),
            countdownOn: defaults.bool(forKey: "meetingCountdownOn"),
            countdownWindow: defaults.object(forKey: "meetingCountdownWindow") == nil
                ? 15 : max(1, defaults.integer(forKey: "meetingCountdownWindow")),
            prepAttendees: defaults.bool(forKey: "meetingPrepAttendees"))
    }

    func save() {
        let defaults = AppSettings.defaults
        defaults.set(remindersOn, forKey: "meetingRemindersOn")
        defaults.set(lead, forKey: "meetingReminderLead")
        defaults.set(countdownOn, forKey: "meetingCountdownOn")
        defaults.set(countdownWindow, forKey: "meetingCountdownWindow")
        defaults.set(prepAttendees, forKey: "meetingPrepAttendees")
    }

    /// "1 min before", "At start time".
    static func leadTitle(_ lead: TimeInterval) -> String {
        lead == 0 ? "At start time" : "\(Int(lead / 60)) min before"
    }
}

/// The reminders already delivered: delivery key (`ReminderCandidate.deliveryKey`) → the meeting's start. Kept in the
/// defaults so a relaunch never reminds twice; entries go two days after their meeting started.
nonisolated enum ReminderLedger {
    private static let key = "meetingRemindersDelivered"

    static func load() -> [String: Date] {
        (AppSettings.defaults.dictionary(forKey: key) ?? [:]).compactMapValues { $0 as? Date }
    }

    static func save(_ ledger: [String: Date]) {
        AppSettings.defaults.set(ledger, forKey: key)
    }
}

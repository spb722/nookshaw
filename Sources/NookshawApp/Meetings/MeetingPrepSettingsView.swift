import SwiftUI

/// Settings → Meetings, below the calendars (`MeetingsSettingsView.extraSections`): reminders with their lead time and
/// notification permission, the menu-bar countdown, and what meeting prep searches for.
struct MeetingPrepSettingsSections: View {
    let prep: MeetingPrepController

    var body: some View {
        let settings = prep.settings
        SettingsCards {
            GroupCard("Reminders",
                      footnote: settings.remindersOn && prep.permission == .blocked
                          ? "macOS doesn't let Nookshaw show notifications, so reminders can't appear. Allow them for "
                              + "Nookshaw in System Settings → Notifications."
                          : nil) {
                SettingToggle("Remind me before meetings",
                              description: "A notification with Join, not for declined or all-day meetings. Focus and "
                                  + "Do Not Disturb apply as for any app.",
                              isOn: binding(\.remindersOn))
                SettingRow("Remind me") {
                    NookSelect("Remind me", selection: binding(\.lead), options: ReminderSettings.leadChoices,
                               title: ReminderSettings.leadTitle)
                }
                .disabled(!settings.remindersOn)
                if settings.remindersOn, prep.permission == .blocked {
                    SettingRow("Notifications are blocked") {
                        Button("Open Notification Settings…") { ReminderNotifications.openSystemSettings() }
                            .buttonStyle(.nook(.secondary, size: .small))
                    }
                }
            }
            GroupCard("Menu bar & prep",
                      footnote: "A meeting's details list your own files that look related to it, found in Nookshaw's "
                          + "index on this Mac from its title and notes (links and dial-in details left out). No AI, and "
                          + "nothing leaves the Mac.") {
                SettingToggle("Show a countdown in the menu bar", isOn: binding(\.countdownOn))
                SettingRow("Starting") {
                    NookSelect("Starting", selection: binding(\.countdownWindow), options: ReminderSettings.windowChoices) {
                        "\($0) min before"
                    }
                }
                .disabled(!settings.countdownOn)
                SettingToggle("Include attendee names when finding related files", isOn: binding(\.prepAttendees))
            }
        }
        .onAppear { prep.checkPermission() }
    }

    private func binding<Value>(_ path: WritableKeyPath<ReminderSettings, Value>) -> Binding<Value> {
        Binding(get: { prep.settings[keyPath: path] }, set: { value in prep.update { $0[keyPath: path] = value } })
    }
}

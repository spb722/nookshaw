import AppKit
import NookshawKit
import SwiftUI

/// Settings → Meetings: the switch (off by default), where the meetings come from and that they stay on the Mac, the
/// calendar access state with the button that fixes it, and, once access is granted, the calendars by account.
struct MeetingsSettingsView: View {
    @Bindable var state: SettingsState
    /// More sections for the tab, shown while Meetings is on (meeting reminders add theirs here).
    static var extraSections: [() -> AnyView] = []

    var body: some View {
        let meetings = state.app.meetings!
        SettingsCards {
            GroupCard(footnote: "Read from the calendars on this Mac: add Google, Exchange or iCloud accounts in System "
                          + "Settings → Internet Accounts. No sign-in, and meetings stay on this Mac: they're never sent "
                          + "anywhere or logged.") {
                SettingToggle("Show upcoming meetings",
                              description: "Today's and tomorrow's meetings in the menu bar and the Meetings window, "
                                  + "with Join for Google Meet, Zoom, Teams and Webex.",
                              isOn: Binding(get: { meetings.enabled }, set: { meetings.setEnabled($0) }))
                if meetings.enabled, let access = meetings.source.access {
                    SettingRow("Calendar access",
                               description: access == .granted ? nil : MeetingsView.accessText(access)) {
                        HStack(spacing: 8) {
                            switch access {
                            case .granted:
                                NookTag(access.label, style: .accent2, icon: .check)
                            case .notDetermined:
                                SettingValue(access.label)
                                Button("Allow…") { meetings.fixAccess() }
                                    .buttonStyle(.nook(.secondary, size: .small))
                            default:
                                NookTag(access.label, style: .accent)
                                Button("Open System Settings…") { meetings.fixAccess() }
                                    .buttonStyle(.nook(.secondary, size: .small))
                            }
                        }
                    }
                }
            }
            if meetings.enabled, let access = meetings.source.access {
                if access == .granted {
                    CalendarChecklist(meetings: meetings)
                }
                ForEach(Array(Self.extraSections.enumerated()), id: \.offset) { $0.element() }
            }
        }
    }
}

/// The Mac's event calendars, each with its colour, its account and a checkbox. New ones come checked.
private struct CalendarChecklist: View {
    let meetings: MeetingsController

    var body: some View {
        let calendars = meetings.source.calendars.sorted {
            $0.account == $1.account ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.account < $1.account
        }
        GroupCard("Calendars") {
            if calendars.isEmpty {
                CardNote("No calendars on this Mac yet. Add an account in System Settings → Internet Accounts.")
            }
            ForEach(calendars) { calendar in
                CardRow(verticalPadding: 12) {
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(get: { !meetings.excluded.contains(calendar.id) },
                                             set: { meetings.setCalendar(calendar.id, included: $0) })) {
                            HStack(spacing: 8) {
                                Circle().fill(calendar.color).frame(width: 10, height: 10)
                                    .accessibilityHidden(true)
                                Text(calendar.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        .toggleStyle(.nookCheckbox)
                        .accessibilityLabel("\(calendar.title), \(calendar.account)")
                        Spacer(minLength: 8)
                        SettingValue(calendar.account)
                    }
                }
            }
        }
    }
}

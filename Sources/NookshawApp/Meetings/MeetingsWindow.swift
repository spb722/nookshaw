import AppKit
import NookshawKit
import SwiftUI

/// The Meetings view's window, built when first shown and freed when closed, as the search window is. The Dock icon
/// shows while it's open (`featureWindowsOpen`), and the minute tick runs only while it's open.
final class MeetingsWindowController: NSObject, NSWindowDelegate {
    unowned let app: AppController
    unowned let meetings: MeetingsController
    private var window: NSWindow?

    init(app: AppController, meetings: MeetingsController) {
        self.app = app
        self.meetings = meetings
    }

    /// Built and not closed (offscreen runs never show it, so this, not `isVisible`, is what the tick follows).
    var isOpen: Bool { window != nil }
    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        app.present(window)
        meetings.windowChanged()
    }

    func close() {
        window?.close()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Meetings"
        window.applyNookTitledChrome()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 380, height: 300)
        window.contentView = NSHostingView(rootView: MeetingsView(meetings: meetings).nookWindow())
        window.center()
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        meetings.windowChanged()
        app.windowClosed()
    }
}

/// Today and Tomorrow under display headings: each day's all-day events on one line, then its timed meetings in start
/// order with their time range, title and calendar (and its colour). The next meeting is the sage card with the only
/// filled Join and how soon it starts; later meetings with a link get an outlined Join. Off, or without calendar
/// access, it says so and offers the fix instead.
struct MeetingsView: View {
    let meetings: MeetingsController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if !meetings.enabled {
                MeetingsNotice(title: "Meetings is off",
                               text: "Turn it on in Settings to see today's and tomorrow's meetings from this Mac's "
                                + "calendars, and join them in one click.",
                               button: "Open Settings…") { meetings.app.showSettings(.meetings) }
            } else if let access = meetings.source.access, access != .granted {
                MeetingsNotice(title: Self.accessTitle(access), text: Self.accessText(access),
                               button: access == .notDetermined ? "Allow Calendar Access…" : "Open System Settings…") {
                    meetings.fixAccess()
                }
            } else {
                list
            }
        }
        .frame(minWidth: 380, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    }

    private var list: some View {
        let now = meetings.now
        // The one meeting the card is for: the one on now, else the next to start (tomorrow's first if today is done).
        let next = meetings.nextUp(now: now).first?.occurrenceID
        let days = meetings.days(now: now)
        // A meeting across midnight is listed under both days; only the first one gets the card.
        let cardDay = days.firstIndex { $0.timed.contains { $0.occurrenceID == next } }
        return ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.space(6)) {
                    ForEach(Array(days.enumerated()), id: \.offset) { offset, day in
                        DaySection(meetings: meetings, day: day, isToday: offset == 0,
                                   next: offset == cardDay ? next : nil, now: now)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if let id = meetings.highlighted { scroller.scrollTo(id, anchor: .center) } }
            .onChange(of: meetings.highlighted) { _, id in
                if let id { withAnimation(reduceMotion ? nil : .default) { scroller.scrollTo(id, anchor: .center) } }
            }
        }
    }

    static func accessTitle(_ access: MeetingsAccess) -> String {
        switch access {
        case .notDetermined: "Nookshaw needs calendar access"
        case .writeOnly: "Nookshaw can only add events"
        default: "Calendar access is off"
        }
    }

    static func accessText(_ access: MeetingsAccess) -> String {
        switch access {
        case .notDetermined:
            "Allow full access to show your meetings. They're read on this Mac and stay on it."
        case .restricted:
            "This Mac doesn't allow apps to read calendars (a profile or Screen Time sets this)."
        case .writeOnly:
            "To show meetings, Nookshaw needs full access: turn it on for Nookshaw in Privacy & Security → Calendars."
        default:
            "Turn it on for Nookshaw in Privacy & Security → Calendars, then come back: meetings show up right away."
        }
    }

    /// "10:00", in the user's style and the meetings' time zone.
    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: MeetingsClock.calendar.timeZone))
    }
}

private struct DaySection: View {
    let meetings: MeetingsController
    let day: MeetingFilter.Day
    let isToday: Bool
    let next: String?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(isToday ? "Today" : "Tomorrow")
                    .font(.nookDisplay(isToday ? 32 : 26))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                // "Tuesday, 20 October"
                Text(day.date.formatted(Date.FormatStyle(timeZone: MeetingsClock.calendar.timeZone)
                    .weekday(.wide).day().month(.wide)))
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            if !day.allDay.isEmpty {
                AllDayLine(events: day.allDay, meetings: meetings)
            }
            if day.timed.isEmpty {
                Text(isToday ? "No more meetings today" : "No meetings tomorrow")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(day.timed, id: \.occurrenceID) { event in
                        MeetingRow(meetings: meetings, event: event, isNext: event.occurrenceID == next, now: now)
                            .id(event.occurrenceID)
                    }
                }
            }
        }
    }
}

/// One all-day event is a single tag; several keep their calendar colours and wrap instead of cutting titles off.
private struct AllDayLine: View {
    let events: [CalendarEvent]
    let meetings: MeetingsController

    var body: some View {
        FlowRow(spacing: 6, leading: true) {
            if events.count != 1 { NookTag("All day", style: .accent) }
            ForEach(events, id: \.occurrenceID) { event in
                let calendar = meetings.calendar(event.calendarID)
                let title = MeetingLabels.short(event.title)
                if events.count == 1 {
                    NookTag("All day · \(title)", style: .accent)
                        .help(calendar.map { "\(event.title) — \($0.title)" } ?? event.title)
                } else {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(calendar?.color ?? Theme.textSecondary)
                            .frame(width: 7, height: 7)
                        Text(title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Pill().fill(Theme.surfaceRaised))
                    .help(calendar.map { "\(event.title) — \($0.title)" } ?? event.title)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("All day: \(title)" + (calendar.map { ", \($0.title)" } ?? ""))
                }
            }
        }
    }
}

private struct MeetingRow: View {
    let meetings: MeetingsController
    let event: CalendarEvent
    /// The sage card, with the filled Join and "In n min".
    let isNext: Bool
    let now: Date

    var body: some View {
        let calendar = meetings.calendar(event.calendarID)
        let happening = event.start <= now && event.end > now
        let highlighted = meetings.highlighted == event.occurrenceID
        let range = "\(MeetingsView.time(event.start)) – \(MeetingsView.time(event.end))"
        HStack(alignment: .center, spacing: 14) {
            Circle()
                .fill(calendar?.color ?? Theme.textSecondary)
                .frame(width: 10, height: 10)
                .accessibilityLabel("\(calendar?.title ?? "Calendar") colour")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isNext {
                        // "In 10 min · 10:00 – 10:30", "Now · 10:00 – 10:30"
                        Text("\(Self.soon(event, now: now)) · \(range)")
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(Self.cardDetail)
                    } else {
                        Text(range)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                        if happening { NookTag("Now", style: .accent2) }
                    }
                }
                Text(event.title.isEmpty ? "Meeting" : event.title)
                    .font(.system(size: isNext ? 16 : 15, weight: isNext ? .bold : .semibold))
                    .foregroundStyle(isNext ? Self.cardTitle : Theme.text)
                    .lineLimit(1)
                if let calendar {
                    Text(calendar.title)
                        .font(.system(size: 12))
                        .foregroundStyle(isNext ? Self.cardDetail : Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The meeting's details and related files (meeting prep), the way to them besides a reminder or the menu.
            if meetings.detailsOpener != nil {
                NookIconButton(.info, label: "Details and related files") { meetings.showDetails(event) }
            }
            if let link = event.meetingLink {
                Button { meetings.join(event) } label: {
                    Label { Text("Join") } icon: { Image(nook: .video).nookIcon(size: 14) }
                }
                .buttonStyle(.nook(isNext ? .primary : .secondary))
                .help(Self.provider(link.provider))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isNext ? 14 : 12)
        .background {
            if isNext {
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Self.cardFill)
            } else {
                SelectableRowBackground(isSelected: highlighted)
            }
        }
        // The card is tinted already; a highlighted card gets the focus ring's colour around it instead.
        .overlay {
            if isNext && highlighted {
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.focus, lineWidth: 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    /// "In 5 min", "In 1 h 10 min", "Now".
    static func soon(_ event: CalendarEvent, now: Date) -> String {
        let text = MeetingLabels.soon(start: event.start, now: now)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func provider(_ provider: MeetingLink.Provider) -> String {
        switch provider {
        case .meet: "Join on Google Meet"
        case .zoom: "Join on Zoom"
        case .teams: "Join on Microsoft Teams"
        case .webex: "Join on Webex"
        case .other: "Open the meeting link"
        }
    }

    // The mock's next-meeting card: sage-200 with sage-800 and -900 text in light; sage-900 with -200 and -100 in dark
    // (as `TextTile`), each pair above 4.5:1.
    private static let cardFill = pair(Palette.sage[200], Palette.sage[900], "meetingCardFill")
    private static let cardDetail = pair(Palette.sage[800], Palette.sage[200], "meetingCardDetail")
    private static let cardTitle = pair(Palette.sage[900], Palette.sage[100], "meetingCardTitle")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}

/// What the view says instead of the list: off, or no access, with the button that fixes it.
private struct MeetingsNotice: View {
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack {
            NookEmptyState(icon: .calendar, title: title, message: text) {
                Button(button, action: action).buttonStyle(.nook(.primary))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

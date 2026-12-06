import AppKit
import NookshawKit

/// The menu-bar menu's Meetings section: "Next up" (at most 3 timed meetings, worked out for the time the menu opens)
/// and Meetings…, or one item leading to Settings when calendar access is missing. Nothing while the feature is off.
extension MeetingsController {
    func menuItems() -> [NSMenuItem] {
        guard enabled, source.isOn else { return [] }
        source.recheck("menu opened")
        guard source.access == .granted else {
            return [.separator(), ActionMenuItem("Allow Calendar Access…") { [weak self] in
                self?.app.showSettings(.meetings)
            }]
        }
        let now = MeetingsClock.now()
        var items: [NSMenuItem] = [.separator(), .sectionHeader(title: "Next up")]
        let next = nextUp(now: now)
        if next.isEmpty {
            let none = NSMenuItem(title: "No upcoming meetings", action: nil, keyEquivalent: "")
            none.isEnabled = false
            items.append(none)
        }
        let columns = MenuColumns(next.map { Self.menuParts($0, now: now) })
        for event in next {
            let title = Self.menuTitle(event, now: now)
            let parts = Self.menuParts(event, now: now)
            // A row with a link joins in one click; without one it opens the meeting's details.
            let rows: [NSMenuItem]
            if event.meetingLink == nil {
                let row = ActionMenuItem(title) { [weak self] in self?.showDetails(event) }
                row.show(columns.line(parts))
                rows = [row]
            } else {
                // Holding Option turns Join into the details (and its related files).
                let details = ActionMenuItem(title + " — Details") { [weak self] in self?.showDetails(event) }
                details.keyEquivalentModifierMask = .option
                details.isAlternate = true
                details.show(columns.line(parts, action: "Details"))
                let join = ActionMenuItem(title + " — Join") { [weak self] in self?.join(event) }
                join.show(columns.line(parts, action: "Join"))
                rows = [join, details]
            }
            for row in rows { row.identifier = .meetingRow }
            items += rows
        }
        items.append(ActionMenuItem("Meetings…") { [weak self] in self?.window.show() })
        return items
    }

    /// A menu item's title for the log: a meeting row's only for `-debugMeetings` fixtures, since real meeting titles
    /// never reach the log (`-debugMenu` and the other hooks that log the menu).
    static func loggedTitle(_ item: NSMenuItem) -> String {
        guard item.identifier == .meetingRow, !ReminderNotifications.fixture else { return item.title }
        return "(a meeting)" + ([" — Join", " — Details"].first { item.title.hasSuffix($0) } ?? "")
    }

    /// "10:00  Standup · Now", "11:00  Design review · in 50 min", "Tomorrow 9:00  Planning". The plain title that
    /// `performItem(titled:)`, `describeMenu()` and the debug hooks match on; the menu shows `attributedTitle` (D8).
    static func menuTitle(_ event: CalendarEvent, now: Date) -> String {
        let parts = menuParts(event, now: now)
        return "\(parts.time)  \(parts.rest)"
    }

    /// The row's two halves: when ("10:00", "Tomorrow 9:00") and what ("Standup · in 10 min", or the title tomorrow).
    static func menuParts(_ event: CalendarEvent, now: Date) -> (time: String, rest: String) {
        let calendar = MeetingsClock.calendar
        let time = MeetingsView.time(event.start)
        let title = MeetingLabels.short(event.title)
        if !calendar.isDate(event.start, inSameDayAs: now), event.start > now {
            return ("Tomorrow \(time)", title)
        }
        return (time, "\(title) · \(MeetingLabels.soon(start: event.start, now: now))")
    }
}

/// One line per "Next up" row (D8): the time in the secondary color, the title and how soon, and Join or Details
/// right-aligned. The tab stops come from the widest row, so every row's columns line up.
private struct MenuColumns {
    private let font = NSFont.menuFont(ofSize: 0)
    private let paragraph = NSMutableParagraphStyle()

    init(_ rows: [(time: String, rest: String)]) {
        let font = self.font
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        let when = (rows.map { width($0.time) }.max() ?? 0) + 12
        let what = (rows.map { width($0.rest) }.max() ?? 0) + 28
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: when),
                              NSTextTab(textAlignment: .right, location: when + what + width("Details"))]
    }

    func line(_ parts: (time: String, rest: String), action: String? = nil) -> NSAttributedString {
        let line = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        // The system color, not the theme's: the menu turns it light on the highlighted row, where a fixed one is lost.
        let secondary = base.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }
        line.append(NSAttributedString(string: parts.time + "\t", attributes: secondary))
        line.append(NSAttributedString(string: parts.rest, attributes: base))
        if let action { line.append(NSAttributedString(string: "\t" + action, attributes: secondary)) }
        return line
    }
}

private extension NSMenuItem {
    /// Shows `line` while keeping the plain `title` the hooks match on: setting `attributedTitle` replaces the title
    /// with the line's text, and setting the title back leaves the attributed one in place.
    func show(_ line: NSAttributedString) {
        let plain = title
        attributedTitle = line
        title = plain
    }
}

extension NSUserInterfaceItemIdentifier {
    /// The menu's "Next up" rows, whose titles are meeting titles.
    static let meetingRow = NSUserInterfaceItemIdentifier("meetingRow")
}

import Foundation

/// The words the menu and the Meetings view put next to a meeting.
public enum MeetingLabels {
    /// "Now" once it has started, else how soon it starts: "in 5 min", "in 1 h", "in 2 h 15 min".
    public static func soon(start: Date, now: Date) -> String {
        guard start > now else { return "Now" }
        let minutes = Int(ceil(start.timeIntervalSince(now) / 60))
        guard minutes >= 60 else { return "in \(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "in \(hours) h" : "in \(hours) h \(rest) min"
    }

    /// A title for one line of a menu: whitespace collapsed, cut to `limit` characters with "…", "Meeting" if empty.
    public static func short(_ title: String, limit: Int = 40) -> String {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty else { return "Meeting" }
        return title.count > limit ? String(title.prefix(limit - 1)) + "…" : title
    }
}

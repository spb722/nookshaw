import Foundation

public enum CountdownText {
    /// Fit the title around an intact time. Return time alone if even `… · time` cannot fit,
    /// or an empty string if the time itself is too wide. The caller supplies its font's width measure.
    public static func layout(title: String, time: String, maxWidth: Double,
                              measure: (String) -> Double) -> String {
        guard maxWidth >= 0, measure(time) <= maxWidth else { return "" }
        let normalized = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = normalized.isEmpty ? "Meeting" : normalized
        let suffix = time.isEmpty ? "" : " · " + time
        if measure(title + suffix) <= maxWidth { return title + suffix }
        var best = "…" + suffix
        guard measure(best) <= maxWidth else { return time }
        let characters = Array(title)
        var lower = 1, upper = characters.count - 1
        while lower <= upper {
            let length = lower + (upper - lower) / 2
            let prefix = characters.prefix(length).reversed().drop(while: \.isWhitespace).reversed()
            let candidate = String(prefix) + "…" + suffix
            if measure(candidate) <= maxWidth {
                best = candidate
                lower = length + 1
            } else {
                upper = length - 1
            }
        }
        return best
    }

    public static func make(title: String, start: Date, now: Date) -> String? {
        let remaining = start.timeIntervalSince(now)
        guard remaining > 0, remaining.isFinite else { return nil }
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let name = title.isEmpty ? "Meeting" : title
        let shortened = name.count > 20 ? String(name.prefix(19)) + "…" : name
        let minutes = ceil(remaining / 60)
        return "\(shortened) in \(String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), minutes)) min"
    }
}

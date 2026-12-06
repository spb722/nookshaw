import Foundation

public enum MeetingPrepQuery {
    /// Line prefixes, kept together so changed invite templates are easy to update.
    public static let boilerplate: [String: [String]] = [
        "zoom": ["join zoom meeting", "join our cloud hd video meeting", "meeting id", "passcode", "password",
                 "one tap mobile", "one-tap mobile", "dial by your location", "dial by location", "find your local number",
                 "join by sip", "join by h.323", "join instructions", "invite link"],
        "meet": ["join with google meet", "joining info", "video call link", "join by phone", "more phone numbers",
                 "or dial", "pin:"],
        "teams": ["microsoft teams meeting", "microsoft teams", "join the meeting now", "click here to join",
                  "learn more about teams", "meeting options", "need help", "dial in by phone",
                  "phone conference id", "conference id", "find a local number", "reset dial-in pin",
                  "for organizers", "join on a video conferencing device", "video id", "tenant key"],
        "webex": ["join webex meeting", "join meeting", "join from the meeting link", "join from a video system",
                  "join by video system", "join by phone", "meeting number", "meeting password", "access code",
                  "global call-in numbers", "toll-free calling restrictions", "tap to join from a mobile device",
                  "you can also dial", "host key", "dial"]
    ]

    public static func build(title: String, notes: String? = nil, attendees: [String] = [],
                             includeAttendees: Bool = false, ownIdentities: [String] = []) -> String? {
        // The title is always kept: only links, emails and phone numbers come out of it, never a whole line.
        var lines = clean(title, isTitle: true) + clean(notes ?? "")
        if includeAttendees {
            let own = Set(ownIdentities.map(normalized))
            for attendee in attendees {
                // Match before stripping email, otherwise "Own Name <own@email>" could evade exclusion.
                let identities = [attendee] + matches(#"[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}.\-]+\.[\p{L}]{2,}"#, in: attendee)
                let display = replacing(#"<[^>]*>"#, in: attendee, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !identities.contains(where: { own.contains(normalized($0)) }), !own.contains(normalized(display)) {
                    lines += clean(display)
                }
            }
        }
        var seen = Set<String>()
        lines = lines.filter { seen.insert(normalized($0)).inserted }
        let query = String(lines.joined(separator: " ").prefix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
        let generic: Set<String> = ["a", "an", "the", "and", "or", "to", "of", "for", "with", "in", "on", "at", "is",
                                    "meeting", "meetings", "call", "sync", "conference", "online", "virtual", "video", "join"]
        let words = matches(#"[\p{L}]+"#, in: query.lowercased())
        return words.contains(where: { !generic.contains($0) }) ? query : nil
    }

    private static func clean(_ text: String, isTitle: Bool = false) -> [String] {
        // Preserve line boundaries when invites arrive as simple HTML.
        var text = replacing(#"(?i)<(?:br\s*/?|/p|/div)>"#, in: text, with: "\n")
        text = replacing(#"<[^>]*>"#, in: text, with: " ")
        text = text.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        return text.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = normalized(trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "-*•_ "))
            if !isTitle, boilerplate.values.joined().contains(where: { prefix in
                lower == prefix || lower.hasPrefix(prefix + " ") || lower.hasPrefix(prefix + ":") ||
                    lower.hasPrefix(prefix + "?")
            }) { return nil }
            var value = replacing(#"(?i)\b[a-z][a-z0-9+.-]*:(?://)?[^\s<>]+"#, in: trimmed, with: " ")
            value = replacing(#"[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}.\-]+\.[\p{L}]{2,}"#, in: value, with: " ")
            value = replacing(#"(?i)\b(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s<>]*)?"#, in: value, with: " ")
            // Judge digit-heavy lines before phone numbers go, or a dial-in line keeps only its "US (San Jose)" label.
            let letters = value.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            let digits = value.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
            guard isTitle || (letters > 0 && digits < letters) else { return nil }
            // A line led by a number is a dial-in entry ("+1-650-479-3208 United States Toll").
            let lead = value.trimmingCharacters(in: .whitespaces)
            if !isTitle, phones(in: lead).first?.lowerBound == lead.startIndex { return nil }
            // Phone numbers also occur beside real agenda prose, rather than on a separate line.
            for range in phones(in: value).reversed() { value.replaceSubrange(range, with: " ") }
            value = replacing(#"\s+"#, in: value, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }

    /// Number runs shaped like a phone number: led by "+", or at least 10 digits with separators. So a date
    /// ("2026-10-20") or a ticket number ("INV 123456789") stays.
    private static func phones(in text: String) -> [Range<String.Index>] {
        let pattern = #"(?<!\p{L})\+?\(?\d[\d ()#,.*\-]{6,}\d#?(?:\s*(?:ext\.?|x)\s*\d+)?"#
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let run = text[range]
            let digits = run.count(where: \.isNumber)
            let separated = run.contains(where: { " ()-.".contains($0) })
            return run.hasPrefix("+") || (digits >= 10 && separated) ? range : nil
        }
    }

    private static func normalized(_ text: String) -> String {
        replacing(#"\s+"#, in: text, with: " ").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
}

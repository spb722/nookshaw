/// Keycap glyphs as words, for VoiceOver: ["⌘", "↩"] → "Command Return".
public enum KeyNames {
    /// The caps as words. A cap the table knows reads as its name ("⌘" → "Command", "esc" → "Escape"); a combined cap
    /// with a known glyph in it reads glyph by glyph ("⌘↩" → "Command Return", "⌘C" → "Command C"); any other cap
    /// ("Space", "K", "F5") reads as written.
    public static func spoken(_ caps: [String]) -> String {
        caps.map(spoken).joined(separator: " ")
    }

    public static func spoken(_ cap: String) -> String {
        if let word = name(cap) { return word }
        let glyphs = cap.map(String.init)
        guard glyphs.count > 1, glyphs.contains(where: { name($0) != nil }) else { return cap }
        return glyphs.map { name($0) ?? $0.uppercased() }.joined(separator: " ")
    }

    private static func name(_ cap: String) -> String? {
        words[cap] ?? words[cap.lowercased()]
    }

    private static let words: [String: String] = [
        "⌘": "Command", "⇧": "Shift", "⌥": "Option", "⌃": "Control", "fn": "Function",
        "↩": "Return", "⏎": "Return", "⌅": "Enter", "⇥": "Tab", "⌫": "Delete", "⌦": "Forward Delete",
        "⎋": "Escape", "esc": "Escape", "space": "Space", "␣": "Space",
        "↑": "Up Arrow", "↓": "Down Arrow", "←": "Left Arrow", "→": "Right Arrow",
        "⇞": "Page Up", "⇟": "Page Down", "↖": "Home", "↘": "End",
    ]
}

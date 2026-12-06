public enum TextExcerpt {
    /// Collapse line breaks and other whitespace for a tile, limiting by whole user-perceived characters.
    /// The limit includes the ellipsis when text is omitted.
    public static func firstLines(_ text: String, maxChars: Int = 160) -> String {
        guard maxChars > 0 else { return "" }
        var collapsed = "", count = 0
        var needsSpace = false
        for character in text {
            if character.isWhitespace {
                needsSpace = count > 0
                continue
            }
            if count == maxChars || (needsSpace && count == maxChars - 1) {
                let prefix = collapsed.prefix(maxChars - 1)
                return String(prefix.reversed().drop(while: \.isWhitespace).reversed()) + "…"
            }
            if needsSpace {
                collapsed.append(" ")
                count += 1
                needsSpace = false
            }
            collapsed.append(character)
            count += 1
        }
        return collapsed
    }
}

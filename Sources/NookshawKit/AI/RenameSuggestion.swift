import Foundation

/// Turns what a model suggested into a file name that's safe to rename to: one line, no quotes or chatter, the
/// original extension kept, lowercase words joined by hyphens, at most `maxLength` characters, and a `-2`, `-3`… when
/// the name is taken. Letters of every script stay (a Bengali name stays Bengali); anything else becomes a hyphen.
/// It only suggests: renaming waits for the user's confirmation.
public enum RenameSuggestion {
    /// Characters before the extension.
    public static let maxLength = 60

    /// The name to offer for the file called `original`, or nil when nothing usable is left (the model said nothing,
    /// or only punctuation). `taken` says whether a name is in use in the folder; it's asked case-insensitively, as
    /// the Mac's disks compare names.
    public static func sanitize(_ suggestion: String, original: String,
                                taken: (String) -> Bool = { _ in false }) -> String? {
        let originalExtension = (original as NSString).pathExtension
        var name = firstLine(of: suggestion)
        // The model may add an extension of its own (or repeat the original): it goes; the original's is put back.
        let suggested = (name as NSString).pathExtension
        if !suggested.isEmpty, suggested.count <= 5, suggested.allSatisfy({ $0.isLetter || $0.isNumber }) {
            name = (name as NSString).deletingPathExtension
        }
        let base = cut(slug(name), to: maxLength)
        guard !base.isEmpty else { return nil }
        let candidate = joined(base, originalExtension)
        guard candidate.lowercased() != original.lowercased() else { return original }
        return unique(base, extension: originalExtension, original: original, taken: taken)
    }

    /// `base` + `extension`, or the first `base-2`, `base-3`… that isn't taken, never cutting past `maxLength`. The
    /// file's own name counts as free (renaming to it changes nothing).
    public static func unique(_ base: String, extension ext: String, original: String = "",
                              taken: (String) -> Bool) -> String {
        func isFree(_ name: String) -> Bool { name.lowercased() == original.lowercased() || !taken(name) }
        let plain = joined(base, ext)
        if isFree(plain) { return plain }
        var number = 2
        while true {
            let suffix = "-\(number)"
            let name = joined(cut(base, to: maxLength - suffix.count) + suffix, ext)
            if isFree(name) { return name }
            number += 1
        }
    }

    /// The model's reply down to its name: the first line with words, without a "Name:" label, list marks or quotes.
    static func firstLine(of reply: String) -> String {
        let line = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.contains(where: { $0.isLetter || $0.isNumber }) } ?? ""
        var text = Substring(line)
        if let colon = text.firstIndex(of: ":"),
           ["name", "file name", "filename", "suggested name", "new name"]
            .contains(text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) {
            text = text[text.index(after: colon)...]
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'`*-•“”‘’«»"))
    }

    /// Lowercase words of letters, marks and digits, joined by single hyphens.
    static func slug(_ text: String) -> String {
        var result = ""
        var gap = false
        for scalar in text.lowercased().unicodeScalars {
            let keep = CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                || CharacterSet.nonBaseCharacters.contains(scalar)   // Bengali vowel signs, Arabic harakat
            if keep {
                if gap, !result.isEmpty { result += "-" }
                result.unicodeScalars.append(scalar)
                gap = false
            } else {
                gap = true
            }
        }
        return result
    }

    /// At most `length` characters, at a hyphen when there's one in the second half (a whole word is nicer).
    static func cut(_ slug: String, to length: Int) -> String {
        guard slug.count > length else { return slug }
        let prefix = slug.prefix(max(1, length))
        if let hyphen = prefix.lastIndex(of: "-"), prefix.distance(from: prefix.startIndex, to: hyphen) >= length / 2 {
            return String(prefix[..<hyphen])
        }
        return String(prefix).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func joined(_ base: String, _ ext: String) -> String {
        ext.isEmpty ? base : "\(base).\(ext)"
    }
}

import Foundation

/// What other features read of a clip: the terminal's previews (`nook clip list`) and the text AI's Summarize works
/// on. Pictures count by the words read in them, never by their pixels.
public enum ClipText {
    /// A preview is one line of at most this many characters (`--full` prints everything).
    public static let previewLength = 80

    /// Everything the clip holds as text: its text, the link, its files' paths, or the words read in its picture
    /// ("Image" before they're read).
    public static func full(_ clip: ClipRecord) -> String {
        switch clip.kind {
        case .text: return clip.text ?? ""
        case .link: return clip.url?.absoluteString ?? clip.text ?? ""
        case .files: return clip.files.map(\.path).joined(separator: "\n")
        case .image:
            let words = clip.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return words.isEmpty ? "Image" : "Image: \(words)"
        }
    }

    /// The first line with something on it, cut to `previewLength` characters with "…". Files show their names.
    public static func preview(_ clip: ClipRecord) -> String {
        let text = clip.kind == .files ? clip.files.map(\.lastPathComponent).joined(separator: ", ") : full(clip)
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if line.count > previewLength {
            return String(line.prefix(previewLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        // More lines after it: say so, within the length.
        return text.split(whereSeparator: \.isNewline).count > 1 && line.count < previewLength ? line + "…" : line
    }

    /// The text Summarize reads: the item's text, else the words read in its picture. Nil for an item without text
    /// (a link, files, a picture with no words), which gets the no-text answer and asks no model.
    public static func summaryText(_ clip: ClipRecord) -> String? {
        [clip.kind == .text ? clip.text : nil, clip.ocrText].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Clips never leave the Mac (the clipboard's "Local-only storage"), so Summarize on a clip takes the local model
    /// only: with a cloud provider the item is shown disabled with this line, and `AIActions.summarize(clip:)` refuses.
    public static let cloudSummaryRefusal = "Clipboard items are summarized only by the local model (Settings → AI)"

    /// Why a clip can't be summarized with `provider`, or nil when it can (the local model).
    public static func summaryRefusal(_ provider: AIProviderKind) -> String? {
        provider.isCloud ? cloudSummaryRefusal : nil
    }
}

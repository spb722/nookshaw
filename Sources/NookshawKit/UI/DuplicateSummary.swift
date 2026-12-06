import Foundation

public enum DuplicateSummary {
    /// Counts come from the whole report; bytes come from unique ticked files, even when groups overlap.
    public static func text(ticked: Int, bytes: Int64, exactGroups: Int, lookAlikeGroups: Int,
                            formatBytes: (Int64) -> String = { bytes in
                                let formatter = ByteCountFormatter()
                                formatter.countStyle = .file
                                formatter.allowsNonnumericFormatting = false
                                return formatter.string(fromByteCount: bytes)
                            }) -> String {
        var parts = ["\(ticked) ticked", "frees \(formatBytes(bytes))"]
        var groups: [String] = []
        if exactGroups > 0 { groups.append("\(exactGroups) \(exactGroups == 1 ? "set" : "sets") of copies") }
        if lookAlikeGroups > 0 { groups.append("\(lookAlikeGroups) \(lookAlikeGroups == 1 ? "set" : "sets") of look-alikes") }
        if !groups.isEmpty { parts.append(groups.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

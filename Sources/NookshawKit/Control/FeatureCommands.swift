#if os(macOS)
import Foundation

/// The feature commands' side of protocol v1 that the CLI needs: their requests from the words typed, and their
/// results as short text. The app reads the same argument names (`n`, `action`, `paths`, `folder`, `q`) and answers
/// with the result fields read here, so both ends and the tests share one description.
public enum FeatureCommands {
    /// `nook shelf`'s actions; no word shows the shelf.
    public static let shelfActions = ["show", "add", "list", "clear"]

    /// The request for `command` (lock, next, meetings, join, shelf, dupes, ask) from its words. Paths are made
    /// absolute here, against `workingDirectory`, and must exist: the app is never sent a relative path. Throws a
    /// `usage` failure when the words don't fit (the CLI then prints the command's usage), or `failed` for a path
    /// that isn't there.
    public static func request(_ command: String, words: [String], workingDirectory: String,
                               exists: (String) -> (exists: Bool, folder: Bool) = FeatureCommands.fileState)
        throws -> ControlRequest {
        func none() throws -> ControlRequest {
            guard words.isEmpty else { throw ControlFailure(.usage, "nook \(command) takes no words.") }
            return ControlRequest(cmd: command)
        }
        switch command {
        case "lock", "next", "meetings":
            return try none()
        case "join":
            guard words.count <= 1 else { throw ControlFailure(.usage, "nook join takes one meeting number.") }
            guard let word = words.first else { return ControlRequest(cmd: "join") }
            guard let n = Int(word), n > 0 else { throw ControlFailure(.usage, "Which meeting? A number from `nook meetings`.") }
            return ControlRequest(cmd: "join", args: ["n": .integer(Int64(n))])
        case "shelf":
            let action = words.first ?? "show"
            guard shelfActions.contains(action) else { throw ControlFailure(.usage, "nook shelf: no action \(action).") }
            let rest = Array(words.dropFirst())
            guard action == "add" ? !rest.isEmpty : rest.isEmpty else {
                throw ControlFailure(.usage, action == "add" ? "Add which files?" : "nook shelf \(action) takes no words.")
            }
            var args: [String: ControlValue] = ["action": .string(action)]
            if action == "add" {
                let paths = try rest.map { try existing($0, in: workingDirectory, exists: exists).path }
                args["paths"] = .array(paths.map(ControlValue.string))
            }
            return ControlRequest(cmd: "shelf", args: args)
        case "dupes":
            guard words.count <= 1 else { throw ControlFailure(.usage, "nook dupes takes one folder.") }
            guard let word = words.first else { return ControlRequest(cmd: "dupes") }
            let folder = try existing(word, in: workingDirectory, exists: exists)
            guard folder.folder else { throw ControlFailure(.usage, "\(word) is not a folder.") }
            return ControlRequest(cmd: "dupes", args: ["folder": .string(folder.path)])
        case "ask":
            let question = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { throw ControlFailure(.usage, "Ask what? nook ask \"<question>\"") }
            return ControlRequest(cmd: "ask", args: ["q": .string(question)])
        default:
            throw ControlFailure(.unknown, "Unknown command.")
        }
    }

    /// `path` made absolute against `folder` (a leading ~ is the home folder), tidied, and checked to exist.
    static func existing(_ path: String, in folder: String,
                         exists: (String) -> (exists: Bool, folder: Bool)) throws -> (path: String, folder: Bool) {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (folder as NSString).appendingPathComponent(expanded)
        let tidy = URL(fileURLWithPath: absolute).standardizedFileURL.path
        let state = exists(tidy)
        guard state.exists else { throw ControlFailure(.failed, "No such file or folder: \(path)") }
        return (tidy, state.folder)
    }

    public static func fileState(_ path: String) -> (exists: Bool, folder: Bool) {
        var folder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &folder)
        return (exists, folder.boolValue)
    }

    // MARK: Output

    /// What the CLI prints for a feature command's result; nil when it has no text of its own (then its `message`,
    /// or the JSON, is printed).
    public static func text(_ command: String, _ result: ControlValue) -> String? {
        guard case .object(let fields) = result else { return nil }
        switch command {
        case "next":
            guard case .object(let meeting) = fields["meeting"] else { return nil }
            // The help promises its link: on a line of its own, so it can be copied or clicked.
            return meetingLine(meeting, numbered: false) + (meeting["link"]?.text.map { "\n" + $0 } ?? "")
        case "meetings":
            let timed = fields["meetings"]?.objects ?? [], allDay = fields["all_day"]?.objects ?? []
            return (allDay.map { "   all day  " + ($0["title"]?.text ?? "Meeting") } + timed.map { meetingLine($0, numbered: true) })
                .joined(separator: "\n")
        case "shelf" where fields["items"] != nil:
            return (fields["items"]?.objects ?? []).enumerated().map { index, item in
                let title = item["title"]?.text ?? "Item"
                let place = item["path"]?.text.map(tilde) ?? item["link"]?.text ?? item["kind"]?.text ?? ""
                return "\(index + 1). \(title)" + (place.isEmpty || place == title ? "" : "  \(place)")
                    + (item["missing"]?.bool == true ? "  (missing)" : "")
            }.joined(separator: "\n")
        case "dupes":
            return dupesText(fields)
        case "ask":
            // The answer itself came as `text` events: only the sources are left to print.
            let citations = fields["citations"]?.objects ?? []
            var lines = [""]
            if !citations.isEmpty {
                lines += ["", "Sources:"] + citations.map { citation in
                    "[\(citation["number"]?.int ?? 0)] " + (citation["path"]?.text.map(tilde) ?? "")
                        + (citation["place"]?.text.map { $0.isEmpty ? "" : ", \($0)" } ?? "")
                }
            }
            if let provider = fields["provider"]?.text { lines += ["", "(\(provider))"] }
            return lines.joined(separator: "\n")
        default:
            return nil
        }
    }

    /// "1. 10:00–10:30  Standup  (in 5 min, Google Meet)".
    static func meetingLine(_ meeting: [String: ControlValue], numbered: Bool) -> String {
        let number = numbered ? meeting["number"]?.int.map { "\($0). " } ?? "   " : ""
        let time = meeting["all_day"]?.bool == true ? "all day" : meeting["time"]?.text ?? ""
        let notes = [meeting["soon"]?.text, meeting["provider"]?.text.map(providerName)].compactMap { $0 }
        return number + time + "  " + (meeting["title"]?.text ?? "Meeting")
            + (notes.isEmpty ? "" : "  (" + notes.joined(separator: ", ") + ")")
    }

    static func providerName(_ raw: String) -> String {
        ["meet": "Google Meet", "zoom": "Zoom", "teams": "Teams", "webex": "Webex"][raw] ?? "link"
    }

    /// Each group with the suggested keep marked, then the totals.
    static func dupesText(_ fields: [String: ControlValue]) -> String {
        let groups = fields["groups"]?.objects ?? []
        var lines: [String] = []
        for (index, group) in groups.enumerated() {
            let exact = group["kind"]?.text == "exact"
            lines.append("\(index + 1). " + (exact ? "Exact copies" : "Look alike"))
            for member in group["members"]?.objects ?? [] {
                let keep = member["keep"]?.bool == true
                lines.append("   " + (keep ? "keep " : "     ") + (member["path"]?.text.map(tilde) ?? "")
                             + "  " + byteText(member["size"]?.int ?? 0))
            }
        }
        let exact = groups.filter { $0["kind"]?.text == "exact" }.count
        lines.append("\(exact) exact and \(groups.count - exact) look-alike groups; "
                     + "\(byteText(fields["suggested_bytes"]?.int ?? 0)) could be freed. "
                     + "Nothing was deleted: review them in Nookshaw's Duplicates window.")
        return lines.joined(separator: "\n")
    }

    static func byteText(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

extension ControlValue {
    var text: String? { if case .string(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var int: Int? {
        switch self {
        case .integer(let value): Int(clamping: value)
        case .number(let value) where value.isFinite: Int(value)
        default: nil
        }
    }
    var objects: [[String: ControlValue]] {
        guard case .array(let values) = self else { return [] }
        return values.compactMap { if case .object(let fields) = $0 { fields } else { nil } }
    }
}
#endif

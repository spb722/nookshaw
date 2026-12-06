import Foundation

/// The user commands the CLI and the app agree on. A command is here once its name is part of protocol v1, whether or
/// not this build's app registers it: the app answers `unavailable` for the ones it doesn't have.
public enum ControlCommands {
    /// In `nook help`'s order.
    public static let names = ["open", "find", "clip", "lock", "next", "meetings", "join", "shelf", "dupes", "ask"]

    /// Where the app listens: `~/Library/Application Support/Nookshaw/control.sock`. Tests and dev runs move it
    /// (`NOOKSHAW_CONTROL_SOCKET` for the CLI, `-controlSocket` for the app), so they never touch the real one.
    public static var defaultSocket: URL {
        AppPaths.applicationSupport.appendingPathComponent("control.sock")
    }

    /// How long the CLI waits for each line of a command's answer. Every event line restarts the wait, so these are
    /// the longest silences a command may have, not its running time: `find` may start the query encoder and load
    /// the vectors first; `ask` and `dupes` stream progress, but a model load or a big folder can be quiet for a while.
    public static func idleTimeout(for command: String) -> TimeInterval {
        switch command {
        case "hello": 5
        case "find": 60
        case "ask", "dupes": 300
        default: 15
        }
    }
}

#if os(macOS)
extension ControlValue {
    /// A search hit with the fields of `nook search --json`, so a script reads `nook find --json` the same way.
    public init(hit: SearchHit) {
        var row: [String: ControlValue] = [
            "path": .string(hit.path), "kind": .string(hit.kind.rawValue), "segment": .string(hit.segment.rawValue),
            "segment_id": .integer(hit.segmentID), "score": .number(hit.score), "modified": .number(hit.modified),
            "size": .integer(hit.size), "info": .object(hit.info.mapValues(ControlValue.string))]
        if let z = hit.z { row["z"] = .number(z) }
        if let cosine = hit.cosine { row["cosine"] = .number(cosine) }
        if let rank = hit.keywordRank { row["keyword_rank"] = .integer(Int64(rank)) }
        if let loc = hit.loc { row["loc"] = .number(loc) }
        if let end = hit.locEnd { row["loc_end"] = .number(end) }
        if let focus = hit.focus { row["focus"] = .number(focus) }
        if let excerpt = hit.excerpt { row["excerpt"] = .string(excerpt) }
        self = .object(row)
    }
}
#endif

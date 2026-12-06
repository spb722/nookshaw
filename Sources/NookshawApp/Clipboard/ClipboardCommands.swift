import AppKit
import NookshawKit

/// `nook clip [list|search <words>|copy <n>|clear]` (add-terminal-commands 5.1). Clips are numbered as `clip list`
/// shows the history, newest first, so `copy <n>` takes a number from `list` or `search`. A copy since then shifts the
/// numbers, so `copy` says which clip it took (its kind, source and time, never its contents), and scripts can name
/// the clip by the stable `id` of the JSON rows instead: `copy id:<id>`. Logs never hold clip contents or the words
/// searched for.
extension ClipboardController {
    /// How many `clip list` shows.
    static let terminalListLimit = 20
    /// How far back `copy <n>` and a search's numbers reach.
    static let terminalNumbered = 1000

    func registerCommands(in registry: ControlRegistry) {
        registry.register("clip", availability: { [weak self] in
            guard let self, settings.enabled else {
                return .disabled("Clipboard history is off. Turn it on in Nookshaw's Settings → Clipboard.")
            }
            return .available
        }) { [weak self] request, _ in
            guard let self else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            return try await terminal(request)
        }
    }

    private func terminal(_ request: ControlRequest) async throws -> ControlValue {
        var words: [String] = []
        if case .array(let values) = request.args["argv"] {
            words = values.compactMap { if case .string(let word) = $0 { word } else { nil } }
        }
        let full = request.flag("full")
        let usage = "usage: nook clip [list|search <words>|copy <n>|copy id:<id>|clear] [--full] [--json] [--yes]"
        switch words.first ?? "list" {
        case "list":
            guard words.count <= 1 else { throw ControlFailure(.usage, usage) }
            let limit = Self.terminalListLimit
            let clips = await store.run { try $0.list(limit: limit) } ?? []
            log("control: clip list, \(clips.count) items")
            guard !clips.isEmpty else { throw ControlFailure(.empty, "The clipboard history is empty.") }
            return .array(clips.enumerated().map { Self.row($1, number: $0 + 1, full: full) })
        case "search":
            let text = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { throw ControlFailure(.usage, "Search for what? nook clip search <words>") }
            let started = Date()
            let found = await terminalSearch(text)
            let numbers = await historyNumbers()
            log("control: clip search, \(found.count) items in \(ms(since: started))")
            guard !found.isEmpty else { throw ControlFailure(.empty, "No clips match.") }
            return .array(found.map { Self.row($0, number: numbers[$0.id], full: full) })
        case "copy":
            let id = words.count == 2 && words[1].hasPrefix("id:") ? Int64(words[1].dropFirst(3)) : nil
            let number = words.count == 2 ? Int(words[1]) : nil
            guard id != nil || (number ?? 0) > 0 else {
                throw ControlFailure(.usage, "Copy which clip? nook clip copy <n>, n from nook clip list")
            }
            let name = id.map { "id:\($0)" } ?? "\(number ?? 0)"
            let found: ClipRecord?? = if let id {
                await store.run { try $0.item(id: id) }
            } else {
                await store.run { try $0.list(limit: 1, offset: (number ?? 1) - 1).first }
            }
            guard let found, let clip = found else { throw ControlFailure(.empty, "There's no clip \(name).") }
            guard copy(clip) else { throw ControlFailure(.failed, "Clip \(name)'s picture or file is gone.") }
            log("control: clip copy, a \(clip.kind.rawValue) item")
            // Never the clip itself: only which one went back on the clipboard, so a shifted number shows.
            let which = clip.kind.rawValue + (clip.sourceName.map { " from \($0)" } ?? "") + ", copied "
                + clip.lastCopied.formatted(date: .abbreviated, time: .shortened)
            var result: [String: ControlValue] = [
                "id": .integer(clip.id), "kind": .string(clip.kind.rawValue),
                "message": .string("Copied clip \(name) (\(which)) to the clipboard."),
            ]
            if let number { result["copied"] = .integer(Int64(number)) }
            return .object(result)
        case "clear":
            guard words.count == 1 else { throw ControlFailure(.usage, usage) }
            guard request.flag("yes") else {
                throw ControlFailure(.usage, "Clearing deletes the clipboard history; add --yes to go ahead.")
            }
            let removed = await store.run { try $0.clearHistory(includePinned: false) } ?? 0
            log("control: clip clear, \(removed) items")
            forgetThumbnails()
            reload()
            return .object(["removed": .integer(Int64(removed)),
                            "message": .string("Cleared \(removed) \(removed == 1 ? "clip" : "clips"); pinned ones stay.")])
        default:
            throw ControlFailure(.usage, usage)
        }
    }

    /// Words first, then meaning (when the model is there), as the window searches.
    private func terminalSearch(_ text: String) async -> [ClipRecord] {
        let keyword = await store.run { try $0.keywordSearch(text, limit: 50) } ?? []
        guard let count = await store.run({ try $0.vectorCount() }), count > 0,
              let vector = await embed([text], true)?.first,
              let meaning = await store.run({ try $0.cosineSearch(vector: vector, limit: 50) }) else { return keyword }
        return Array(ClipSearchMerge.merge(keyword: keyword, meaning: meaning).prefix(50))
    }

    /// Each clip's number in `clip list`'s order.
    private func historyNumbers() async -> [Int64: Int] {
        let limit = Self.terminalNumbered
        let ids = await store.run { try $0.list(limit: limit).map(\.id) } ?? []
        return Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0 + 1) })
    }

    /// One clip for the terminal: its number, kind and one-line preview (`--full`: all its text).
    static func row(_ clip: ClipRecord, number: Int?, full: Bool) -> ControlValue {
        var row: [String: ControlValue] = [
            "n": number.map { .integer(Int64($0)) } ?? .null, "id": .integer(clip.id), "kind": .string(clip.kind.rawValue),
            "preview": .string(ClipText.preview(clip)), "pinned": .bool(clip.pinned),
            "copied": .string(ISO8601DateFormatter().string(from: clip.lastCopied)),
            "source": clip.sourceName.map(ControlValue.string) ?? .null,
        ]
        if full { row["text"] = .string(ClipText.full(clip)) }
        return .object(row)
    }
}

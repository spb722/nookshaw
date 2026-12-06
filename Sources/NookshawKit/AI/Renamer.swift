import Foundation

/// One rename in the journal.
public struct RenameEntry: Sendable, Equatable {
    public let id: Int64
    public let batch: Int64
    public let folder: String
    public let oldName: String
    public let newName: String
    public let undone: Bool
    /// The file's number (inode) under its new name, when it could be read.
    public var file: Int64? = nil

    public var oldURL: URL { URL(fileURLWithPath: folder).appendingPathComponent(oldName) }
    public var newURL: URL { URL(fileURLWithPath: folder).appendingPathComponent(newName) }
}

/// The rename journal: every applied rename, by batch, so Undo can put the old names back.
extension AIStore {
    public func nextRenameBatch() throws -> Int64 {
        try locked {
            var last: Int64 = 0
            try db.query("SELECT coalesce(max(batch), 0) FROM renames") { last = $0.int(0) }
            return last + 1
        }
    }

    func journalRename(batch: Int64, folder: String, old: String, new: String, file: Int64? = nil) throws {
        try locked {
            try db.run("INSERT INTO renames(batch, folder, old_name, new_name, at, file) VALUES(?, ?, ?, ?, ?, ?)",
                       [.int(batch), .text(folder), .text(old), .text(new), .double(Date().timeIntervalSince1970),
                        file.map { .int($0) } ?? .null])
        }
    }

    public func renames(batch: Int64) throws -> [RenameEntry] {
        try locked {
            var entries: [RenameEntry] = []
            try db.query("SELECT id, batch, folder, old_name, new_name, undone, file FROM renames WHERE batch = ? "
                         + "ORDER BY id", [.int(batch)]) { row in
                entries.append(RenameEntry(id: row.int(0), batch: row.int(1), folder: row.text(2) ?? "",
                                           oldName: row.text(3) ?? "", newName: row.text(4) ?? "",
                                           undone: row.int(5) != 0, file: row.isNull(6) ? nil : row.int(6)))
            }
            return entries
        }
    }

    /// `undone`: 1 when its old name is back, 2 when Undo had to skip it (moved, deleted, its old name taken), so a
    /// skipped one never keeps older batches from being undone.
    func markUndone(_ id: Int64, skipped: Bool = false) throws {
        try locked { try db.run("UPDATE renames SET undone = ? WHERE id = ?", [.int(skipped ? 2 : 1), .int(id)]) }
    }

    /// The newest batch with a rename not yet undone: what "Undo Rename" reverses.
    public func lastUndoableRenameBatch() throws -> Int64? {
        try locked {
            var batch: Int64?
            try db.query("SELECT max(batch) FROM renames WHERE undone = 0") { batch = $0.isNull(0) ? nil : $0.int(0) }
            return batch
        }
    }
}

/// Renames files the user confirmed, and undoes them. A rename stays in the file's folder, never overwrites (a taken
/// name gets `-2`, `-3`…), keeps the extension, and is journalled in `AIStore`; tags follow the file. Undo puts the old
/// name back where the renamed file (the same file, by its number) is still in place and the old name is free, and
/// reports the rest.
public enum Renamer {
    public struct Request: Sendable, Equatable {
        public let url: URL
        public let newName: String

        public init(url: URL, newName: String) {
            self.url = url
            self.newName = newName
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// The journal's batch (nil when nothing was renamed).
        public var batch: Int64?
        public var renamed: [Moved] = []
        public var skipped: [Skipped] = []
    }

    public struct Moved: Sendable, Equatable {
        public let from: URL
        public let to: URL
    }

    public struct Skipped: Sendable, Equatable {
        public let url: URL
        public let reason: String
    }

    public static let gone = "moved or deleted since"
    public static let oldNameTaken = "another file has its old name now"
    public static let notTheSameFile = "another file has its new name now"
    public static let sameName = "it already has that name"
    public static let notJournalled = "couldn't record it for Undo, so it kept its name"

    /// The file's number (inode): the same file keeps it through a rename, so Undo can tell it from a new one.
    static func fileNumber(_ url: URL, fileManager: FileManager) -> Int64? {
        (try? fileManager.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.int64Value
    }

    /// The name to rename to: the user's text as a single file name, with the original extension when it has none.
    /// Nil when nothing usable is left.
    public static func cleanName(_ typed: String, original: String) -> String? {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return nil }
        let ext = (original as NSString).pathExtension
        if !ext.isEmpty, (name as NSString).pathExtension.lowercased() != ext.lowercased() {
            name += ".\(ext)"
        }
        return name
    }

    /// A move within the folder. A change of case only goes through a temporary name: on a case-insensitive disk the
    /// target "exists" (it's the file itself).
    static func move(_ from: URL, to target: URL, fileManager: FileManager) throws {
        guard from.lastPathComponent != target.lastPathComponent,
              from.lastPathComponent.lowercased() == target.lastPathComponent.lowercased() else {
            return try fileManager.moveItem(at: from, to: target)
        }
        let temporary = from.deletingLastPathComponent().appendingPathComponent(".nook-rename-\(UUID().uuidString)")
        try fileManager.moveItem(at: from, to: temporary)
        do {
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            try? fileManager.moveItem(at: temporary, to: from)
            throw error
        }
    }

    public static func apply(_ requests: [Request], store: AIStore,
                             fileManager: FileManager = .default) throws -> Outcome {
        var outcome = Outcome()
        let batch = try store.nextRenameBatch()
        for request in requests {
            let url = request.url
            let folder = url.deletingLastPathComponent()
            let original = url.lastPathComponent
            guard fileManager.fileExists(atPath: url.path) else {
                outcome.skipped.append(Skipped(url: url, reason: gone))
                continue
            }
            guard let wanted = cleanName(request.newName, original: original) else { continue }
            guard wanted != original else {
                outcome.skipped.append(Skipped(url: url, reason: sameName))
                continue
            }
            let ext = (wanted as NSString).pathExtension
            let base = (wanted as NSString).deletingPathExtension
            // Checked now, not when it was suggested: another rename of this batch may have taken it since.
            let name = RenameSuggestion.unique(base, extension: ext, original: original) { candidate in
                fileManager.fileExists(atPath: folder.appendingPathComponent(candidate).path)
            }
            let target = folder.appendingPathComponent(name)
            do {
                try move(url, to: target, fileManager: fileManager)
            } catch {
                outcome.skipped.append(Skipped(url: url, reason: "\(error.localizedDescription)"))
                continue
            }
            do {
                try store.journalRename(batch: batch, folder: folder.path, old: original, new: name,
                                        file: fileNumber(target, fileManager: fileManager))
            } catch {
                // A rename Undo can't see mustn't stand: the old name goes back, and the rest of the batch goes on.
                try? move(target, to: url, fileManager: fileManager)
                outcome.skipped.append(Skipped(url: url, reason: notJournalled))
                continue
            }
            // The rename stands (journalled, so Undo works) even if its tags couldn't follow.
            try? store.moveTags(from: url.path, to: target.path)
            outcome.renamed.append(Moved(from: url, to: target))
        }
        if !outcome.renamed.isEmpty { outcome.batch = batch }
        return outcome
    }

    /// Undoes `batch`, newest rename first. A file moved or deleted since, or whose old name another file has now, is
    /// skipped and reported; the rest get their old names back.
    public static func undo(batch: Int64, store: AIStore, fileManager: FileManager = .default) throws -> Outcome {
        var outcome = Outcome(batch: batch)
        for entry in try store.renames(batch: batch).reversed() where !entry.undone {
            guard fileManager.fileExists(atPath: entry.newURL.path) else {
                outcome.skipped.append(Skipped(url: entry.newURL, reason: gone))
                try store.markUndone(entry.id, skipped: true)
                continue
            }
            // Renamed, then deleted, then an unrelated file saved under the new name: that one keeps its name.
            if let file = entry.file, let now = fileNumber(entry.newURL, fileManager: fileManager), now != file {
                outcome.skipped.append(Skipped(url: entry.newURL, reason: notTheSameFile))
                try store.markUndone(entry.id, skipped: true)
                continue
            }
            let caseOnly = entry.oldName.lowercased() == entry.newName.lowercased()
            guard caseOnly || !fileManager.fileExists(atPath: entry.oldURL.path) else {
                outcome.skipped.append(Skipped(url: entry.newURL, reason: oldNameTaken))
                try store.markUndone(entry.id, skipped: true)
                continue
            }
            do {
                try move(entry.newURL, to: entry.oldURL, fileManager: fileManager)
            } catch {
                outcome.skipped.append(Skipped(url: entry.newURL, reason: error.localizedDescription))
                continue
            }
            try store.markUndone(entry.id)
            try store.moveTags(from: entry.newURL.path, to: entry.oldURL.path)
            outcome.renamed.append(Moved(from: entry.newURL, to: entry.oldURL))
        }
        return outcome
    }
}

/// Suggest Name: the model's suggestion for a file, made safe (`RenameSuggestion`). Only a suggestion: nothing is
/// renamed until the user confirms (`Renamer.apply`).
public enum SuggestName {
    /// The suggestion for the file at `url` from its text (the first part that fits), or nil when the model gave
    /// nothing usable. `taken` says whether a name is in use in its folder.
    public static func run(url: URL, pieces: [TextPiece], provider: any LLMProvider,
                           taken: @Sendable (String) -> Bool) async throws -> String? {
        let name = url.lastPathComponent
        let empty = PromptBuilder.rename(fileName: name, text: "")
        let promptTokens = try await provider.countTokens(Ask.text(of: empty))
        // A name needs the gist, not the whole file: at most ~1,500 tokens of it.
        let budget = min(1500, Summarize.safe(Chunker.budget(contextTokens: provider.contextTokens,
                                                             promptTokens: promptTokens, answerTokens: empty.maxTokens)))
        let text = Chunker(budget: budget).chunks(pieces).first?.text ?? ""
        let reply = try await Summarize.stream(PromptBuilder.rename(fileName: name, text: text), provider) { _ in }
        return RenameSuggestion.sanitize(reply, original: name, taken: taken)
    }
}

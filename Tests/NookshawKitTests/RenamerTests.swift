import Foundation
import Testing
@testable import NookshawKit

/// Smart rename's apply and undo, on files in a temporary folder only: one rename, a batch with a name taken, the
/// journal, tags following the file, and an undo that skips a file moved or deleted since and undoes the rest.
@Suite struct RenamerTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawRename-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func make(_ names: [String]) throws -> [URL] {
        let files = folder.appendingPathComponent("shots")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        return try names.map { name in
            let url = files.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func oneRenameKeepsTheFolderAndTheExtension() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let shot = try make(["Screenshot 2026-10-17 at 10.42.png"])[0]
        try store.setBatchTags(["Screenshot"], for: shot.path)
        let outcome = try Renamer.apply([Renamer.Request(url: shot, newName: "stripe-dashboard-error")], store: store)
        let renamed = shot.deletingLastPathComponent().appendingPathComponent("stripe-dashboard-error.png")
        #expect(outcome.renamed == [Renamer.Moved(from: shot, to: renamed)])
        #expect(exists(renamed) && !exists(shot))
        #expect(try Data(contentsOf: renamed) == Data("Screenshot 2026-10-17 at 10.42.png".utf8))
        #expect(try store.tags(of: renamed.path) == ["Screenshot"])   // the tag went with it
        let batch = try #require(outcome.batch)
        #expect(try store.renames(batch: batch).map(\.newName) == ["stripe-dashboard-error.png"])
        #expect(try store.lastUndoableRenameBatch() == batch)
    }

    @Test func aBatchNeverOverwritesATakenName() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let files = try make(["a.png", "b.png", "c.png", "error.png"])
        let outcome = try Renamer.apply([Renamer.Request(url: files[0], newName: "error.png"),
                                         Renamer.Request(url: files[1], newName: "error"),
                                         Renamer.Request(url: files[2], newName: "c.png")],   // unchanged: left alone
                                        store: store)
        #expect(outcome.renamed.map(\.to.lastPathComponent) == ["error-2.png", "error-3.png"])
        #expect(try Data(contentsOf: files[3]) == Data("error.png".utf8))   // the one that had the name is untouched
        #expect(exists(files[2]))
        #expect(outcome.skipped == [Renamer.Skipped(url: files[2], reason: Renamer.sameName)])   // said, not silent
        #expect(try store.renames(batch: try #require(outcome.batch)).count == 2)
        #expect(Renamer.cleanName("  new/name:x ", original: "a.PNG") == "new-name-x.PNG")
        #expect(Renamer.cleanName("...", original: "a.png") == nil)
    }

    @Test func undoPutsTheOldNamesBackAndSkipsWhatMoved() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let files = try make(["one.png", "two.png", "three.png"])
        let outcome = try Renamer.apply(files.enumerated().map { Renamer.Request(url: $0.element, newName: "new-\($0.offset)") },
                                        store: store)
        #expect(outcome.renamed.count == 3)
        // Before Undo: one renamed file is moved away, another deleted.
        let elsewhere = folder.appendingPathComponent("moved.png")
        try FileManager.default.moveItem(at: outcome.renamed[0].to, to: elsewhere)
        try FileManager.default.removeItem(at: outcome.renamed[1].to)
        let undone = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(undone.renamed == [Renamer.Moved(from: outcome.renamed[2].to, to: files[2])])
        #expect(Set(undone.skipped.map(\.url)) == [outcome.renamed[0].to, outcome.renamed[1].to])
        #expect(undone.skipped.allSatisfy { $0.reason == Renamer.gone })
        #expect(exists(files[2]) && exists(elsewhere))
        // Undoing again does nothing more to the one already undone.
        let again = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(again.renamed.isEmpty)
    }

    @Test func undoNeverOverwritesAFileThatTookTheOldName() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let file = try make(["report.pdf"])[0]
        let outcome = try Renamer.apply([Renamer.Request(url: file, newName: "q3-report")], store: store)
        try Data("a newer one".utf8).write(to: file)   // a new report.pdf appeared
        let undone = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(undone.renamed.isEmpty && undone.skipped.first?.reason == Renamer.oldNameTaken)
        #expect(try Data(contentsOf: file) == Data("a newer one".utf8))
    }

    /// Renamed, deleted, then an unrelated file saved under the new name: Undo leaves that file alone.
    @Test func undoLeavesAnotherFileThatTookTheNewName() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let file = try make(["a.png"])[0]
        let outcome = try Renamer.apply([Renamer.Request(url: file, newName: "b")], store: store)
        let renamed = outcome.renamed[0].to
        try FileManager.default.removeItem(at: renamed)
        try Data("unrelated".utf8).write(to: renamed)
        let undone = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(undone.renamed.isEmpty && undone.skipped.first?.reason == Renamer.notTheSameFile)
        #expect(try Data(contentsOf: renamed) == Data("unrelated".utf8) && !exists(file))
        #expect(try store.lastUndoableRenameBatch() == nil)
    }

    /// The same file comes back, and its tags with it.
    @Test func undoBringsTheTagsBack() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let file = try make(["a.png"])[0]
        try store.setBatchTags(["Screenshot"], for: file.path)
        let outcome = try Renamer.apply([Renamer.Request(url: file, newName: "b")], store: store)
        let undone = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(undone.renamed.count == 1 && exists(file))
        #expect(try store.tags(of: file.path) == ["Screenshot"])
        #expect(try store.tags(of: outcome.renamed[0].to.path).isEmpty)
    }

    /// The journal fails for one file: that file keeps its name (Undo couldn't reverse it), and the rest go on.
    @Test func aRenameThatCantBeJournalledIsPutBack() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let files = try make(["a.png", "b.png", "c.png"])
        try store.db.execute("CREATE TRIGGER fail BEFORE INSERT ON renames WHEN NEW.old_name = 'b.png' "
                             + "BEGIN SELECT RAISE(ABORT, 'full'); END;")
        let outcome = try Renamer.apply(files.map { Renamer.Request(url: $0, newName: "x-" + $0.lastPathComponent) },
                                        store: store)
        #expect(outcome.renamed.map(\.to.lastPathComponent) == ["x-a.png", "x-c.png"])
        #expect(outcome.skipped == [Renamer.Skipped(url: files[1], reason: Renamer.notJournalled)])
        #expect(exists(files[1]))
        #expect(try store.renames(batch: try #require(outcome.batch)).count == 2)
    }

    @Test func aSkippedUndoDoesNotHideOlderBatches() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let files = try make(["old.png", "newer.png"])
        let first = try Renamer.apply([Renamer.Request(url: files[0], newName: "first")], store: store)
        let second = try Renamer.apply([Renamer.Request(url: files[1], newName: "second")], store: store)
        try FileManager.default.removeItem(at: second.renamed[0].to)
        #expect(try Renamer.undo(batch: try #require(second.batch), store: store).skipped.count == 1)
        // The next Undo reaches the older batch.
        #expect(try store.lastUndoableRenameBatch() == first.batch)
        #expect(try Renamer.undo(batch: try #require(first.batch), store: store).renamed.count == 1)
        #expect(exists(files[0]))
        #expect(try store.lastUndoableRenameBatch() == nil)
    }

    @Test func aChangeOfCaseOnlyRenamesAndUndoes() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let file = try make(["report.pdf"])[0]
        let outcome = try Renamer.apply([Renamer.Request(url: file, newName: "Report.pdf")], store: store)
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(names == ["Report.pdf"])
        #expect(outcome.renamed.count == 1)
        _ = try Renamer.undo(batch: try #require(outcome.batch), store: store)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["report.pdf"])
    }

    @Test func aMissingFileIsReportedNotRenamed() throws {
        let store = try AIStore(directory: folder.appendingPathComponent("ai"))
        let gone = folder.appendingPathComponent("shots/gone.png")
        let outcome = try Renamer.apply([Renamer.Request(url: gone, newName: "x")], store: store)
        #expect(outcome.batch == nil && outcome.skipped.first?.reason == Renamer.gone)
    }

    @Test func suggestNameIsOnlyASuggestion() async throws {
        let shot = try make(["Screenshot 2026-10-17 at 10.42.png", "stripe-dashboard-error.png"])[0]
        let fake = FakeLLM(replies: ["Name: Stripe Dashboard Error.png"])
        let name = try await SuggestName.run(url: shot, pieces: [TextPiece("Stripe dashboard: payment failed")],
                                             provider: fake) { candidate in
            FileManager.default.fileExists(atPath: shot.deletingLastPathComponent().appendingPathComponent(candidate).path)
        }
        #expect(name == "stripe-dashboard-error-2.png")
        #expect(exists(shot))   // nothing renamed
    }
}

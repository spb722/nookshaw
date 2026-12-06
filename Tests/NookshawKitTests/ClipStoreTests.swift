import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipStoreTests {
    @Test func schemaWALAndRoundTrip() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let clip = try #require(try store.insert(text: "hello", sourceBundleID: "org.editor", sourceName: "Editor"))
        try store.pin(id: clip.id)
        let reopened = try context.store()
        let saved = try #require(try reopened.item(id: clip.id))
        #expect(saved.text == "hello")
        #expect(saved.pinned)
        #expect(saved.sourceBundleID == "org.editor")
        #expect(saved.sourceName == "Editor")
        #expect(saved.firstCopied == context.now)
        #expect(saved.lastCopied == context.now)
        #expect(saved.copyCount == 1)
        #expect(saved.hash.count == 64)
        #expect(try reopened.list().map(\.id) == [clip.id])
        var mode: String?
        try store.db.query("PRAGMA journal_mode") { mode = $0.text(0) }
        #expect(mode == "wal")
        var tables: [String] = []
        try store.db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { tables.append($0.text(0)!) }
        #expect(Set(["clips", "clips_fts", "clip_vectors"]).isSubset(of: Set(tables)))
        try store.pin(id: clip.id, pinned: false)
        #expect(try store.item(id: clip.id)?.pinned == false)
        #expect(try store.delete(id: clip.id))
        #expect(try !store.delete(id: clip.id))
        #expect(try reopened.count() == 0)
    }

    @Test func imagesHaveFriendlyNamesAndDeletingRemovesOnlyOwnedData() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let image = try #require(try store.insert(image: clipImage()))
        let path = try #require(image.imagePath)
        #expect(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("Clipboard Image "))
        // The copy time as the user's clock shows it, not UTC (review m2).
        let local = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: context.now)
        let stamp = String(format: "%04d-%02d-%02d at %02d.%02d.%02d", local.year!, local.month!, local.day!,
                           local.hour!, local.minute!, local.second!)
        #expect(URL(fileURLWithPath: path).lastPathComponent == "Clipboard Image \(stamp).png")
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("PNG fixture".utf8))
        #expect(FileManager.default.fileExists(atPath: try #require(image.thumbnailPath)))
        let reference = context.folder.appendingPathComponent("keep.txt")
        try Data("user file".utf8).write(to: reference)
        let files = try #require(try store.insert(files: [reference]))
        #expect(files.files == [reference])
        #expect(try store.delete(id: files.id))
        #expect(try String(contentsOf: reference, encoding: .utf8) == "user file")
        #expect(try store.delete(id: image.id))
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path))
    }

    @Test func imagePathFromDatabaseCannotDeleteAnUnownedFile() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let file = context.folder.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: file)
        let clip = try #require(try store.insert(text: "test"))
        try store.db.run("UPDATE clips SET image_path = ? WHERE id = ?", [.text(file.path), .int(clip.id)])
        try store.delete(id: clip.id)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func symlinkedImageRootCannotWriteOrDeleteUserFiles() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let outside = context.folder.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let marker = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: marker)
        let images = store.directory.appendingPathComponent("images")
        try FileManager.default.removeItem(at: images)
        try FileManager.default.createSymbolicLink(at: images, withDestinationURL: outside)
        #expect(throws: ClipStore.Failure.self) { try store.insert(image: clipImage()) }
        #expect(try store.count() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep.txt"])
    }

    @Test func failedInsertRollsBackRowsAndNewImageFolder() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        try store.db.execute("""
            CREATE TRIGGER reject_image AFTER UPDATE OF image_path ON clips BEGIN
                SELECT RAISE(ABORT, 'test failure');
            END;
            """)
        #expect(throws: Database.Failure.self) { try store.insert(image: clipImage()) }
        #expect(try store.count() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("images").path).isEmpty)
    }

    @Test func textPreservesEmbeddedNullAndUnicodeBytes() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let value = "hello\0world বাংলা العربية"
        let clip = try #require(try store.insert(text: value))
        #expect(clip.text == value)
        #expect(clip.bytes == value.utf8.count)
    }
}

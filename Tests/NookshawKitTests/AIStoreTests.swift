import Foundation
import Testing
@testable import NookshawKit

@Suite struct AIStoreTests {
    let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawAITests-\(UUID().uuidString)")

    @Test func opensAnEmptyFolderWithTheDefaultCategories() throws {
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        let store = try AIStore(directory: folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ai.sqlite").path))
        #expect(try store.categories() == AIStore.defaultCategories)
        var tables: [String] = []
        try store.db.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") {
            tables.append($0.text(0) ?? "")
        }
        #expect(tables == ["categories", "job_items", "jobs", "renames", "tags"])
        var version: Int64 = 0
        try store.db.query("PRAGMA user_version") { version = $0.int(0) }
        #expect(version == AIStore.schemaVersion)
    }

    @Test func reopeningKeepsWhatIsThere() throws {
        do {
            let store = try AIStore(directory: folder)
            try store.db.run("DELETE FROM categories WHERE name = 'Code'")
            try store.db.run("INSERT INTO categories(name, position) VALUES('Tax', 99)")
            try store.db.run("INSERT INTO tags(path, category, source, assigned_at) VALUES('/a/x.pdf', 'Tax', 'user', 1)")
        }
        let again = try AIStore(directory: folder)
        let categories = try again.categories()
        #expect(categories.count == AIStore.defaultCategories.count)
        #expect(!categories.contains("Code"))
        #expect(categories.last == "Tax")
        var tags = 0
        try again.db.query("SELECT COUNT(*) FROM tags") { tags = Int($0.int(0)) }
        #expect(tags == 1)
    }

    @Test func categoriesAreOneEachWhateverTheCase() throws {
        let store = try AIStore(directory: folder)
        #expect(throws: Database.Failure.self) {
            try store.db.run("INSERT INTO categories(name, position) VALUES('invoice', 50)")
        }
    }

    /// A store from before the rename journal kept the file's number gets the column, and keeps its renames.
    @Test func aVersionOneStoreIsMigrated() throws {
        do {
            let store = try AIStore(directory: folder)
            try store.journalRename(batch: 1, folder: "/tmp", old: "a.png", new: "b.png")
            try store.db.execute("ALTER TABLE renames DROP COLUMN file; PRAGMA user_version = 1")
        }
        let store = try AIStore(directory: folder)
        #expect(try store.renames(batch: 1).map(\.newName) == ["b.png"])
        try store.journalRename(batch: 2, folder: "/tmp", old: "c.png", new: "d.png", file: 42)
        #expect(try store.renames(batch: 2).first?.file == 42)
        var version: Int64 = 0
        try store.db.query("PRAGMA user_version") { version = $0.int(0) }
        #expect(version == AIStore.schemaVersion)
    }

    @Test func refusesAStoreFromANewerNookshaw() throws {
        do {
            let store = try AIStore(directory: folder)
            try store.db.execute("PRAGMA user_version = 99")
        }
        #expect(throws: Database.Failure.self) { try AIStore(directory: folder) }
    }
}

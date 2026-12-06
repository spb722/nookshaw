import Foundation
import Testing
@testable import NookshawKit

/// The search window's Folder and Date filters (`SearchScope`), applied before ranking, and a category listed whole.
/// Serialized: the tag lookup is the process's.
@Suite(.serialized) struct SearchScopeTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawScope-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// `docs/` holds three files with both words; `docsbox/` (a sibling whose name starts the same) and `old/` one each
    /// with only "invoice", so they rank below every file in `docs/`. `old/`'s file was last changed in 2020.
    func fixture() throws -> (Searcher, URL) {
        let root = URL(fileURLWithPath: FolderSelection.realPath(folder.path)).appendingPathComponent("files")
        let fm = FileManager.default
        for sub in ["docs", "docsbox", "old"] {
            try fm.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        for name in ["a", "b", "c"] {
            try Data("Stripe invoice \(name) for hosting.".utf8).write(to: root.appendingPathComponent("docs/\(name).txt"))
        }
        try Data("An invoice from the plumber.".utf8).write(to: root.appendingPathComponent("docsbox/plumber.txt"))
        let old = root.appendingPathComponent("old/boiler.txt")
        try Data("The boiler invoice.".utf8).write(to: old)
        try fm.setAttributes([.modificationDate: Self.date(2020, 3, 1)], ofItemAtPath: old.path)
        let store = try IndexStore(directory: folder.appendingPathComponent("index"))
        let embedder = FakeEmbedder()
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })
        _ = try indexer.sync([root])
        try indexer.run()
        return (try Searcher(store: store), root)
    }

    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func names(_ hits: [SearchHit]) -> [String] { hits.map { ($0.path as NSString).lastPathComponent } }

    @Test func aFolderScopeRanksWithinTheFolder() throws {
        let (searcher, root) = try fixture()
        let top = try searcher.search("stripe invoice", queryVector: nil, limit: 3)
        #expect(Set(names(top)) == ["a.txt", "b.txt", "c.txt"])
        // plumber.txt was outside the top 3; scoped to its folder, it's the result.
        let scoped = try searcher.search("stripe invoice", queryVector: nil, limit: 3,
                                         scope: SearchScope(pathPrefixes: [root.appendingPathComponent("docsbox").path]))
        #expect(names(scoped) == ["plumber.txt"])
        // Whole components: "docs" doesn't take "docsbox".
        let docs = try searcher.search("invoice", queryVector: nil,
                                       scope: SearchScope(pathPrefixes: [root.appendingPathComponent("docs").path + "/"]))
        #expect(Set(names(docs)) == ["a.txt", "b.txt", "c.txt"])
    }

    @Test func aDateRangeExcludesFilesOutsideIt() throws {
        let (searcher, _) = try fixture()
        let since2025 = Self.date(2025, 1, 1).timeIntervalSince1970
        let recent = try searcher.search("invoice", queryVector: nil,
                                         scope: SearchScope(modified: since2025..<Double.greatestFiniteMagnitude))
        #expect(!names(recent).contains("boiler.txt") && names(recent).count == 4)
        let older = try searcher.search("invoice", queryVector: nil, scope: SearchScope(modified: 0..<since2025))
        #expect(names(older) == ["boiler.txt"])
    }

    @Test func noScopeReturnsWhatItDidBefore() throws {
        let (searcher, _) = try fixture()
        let plain = try searcher.search("invoice hosting", queryVector: FakeEmbedder.vector(for: "invoice hosting"))
        let empty = try searcher.search("invoice hosting", queryVector: FakeEmbedder.vector(for: "invoice hosting"),
                                        scope: SearchScope())
        #expect(plain.map(\.path) == empty.map(\.path) && plain.map(\.score) == empty.map(\.score))
    }

    @Test func aCategoryIsListedWholeNewestFirst() throws {
        let root = URL(fileURLWithPath: FolderSelection.realPath(folder.path)).appendingPathComponent("many")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ai = try AIStore(directory: folder.appendingPathComponent("ai"))
        for index in 0..<150 {
            let file = root.appendingPathComponent(String(format: "invoice-%03d.txt", index))
            try Data("Invoice number \(index)".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Self.date(2026, 1, 1).addingTimeInterval(Double(index) * 60)],
                                                  ofItemAtPath: file.path)
            try ai.setBatchTags(["Invoice"], for: file.path)
        }
        let store = try IndexStore(directory: folder.appendingPathComponent("index-many"))
        let embedder = FakeEmbedder()
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })
        _ = try indexer.sync([root])
        try indexer.run()
        let searcher = try Searcher(store: store)
        TagFilter.lookup = { typed in
            typed.allSatisfy { TagQuery.matches($0, "Invoice") } ? ((try? ai.paths(taggedWith: ["Invoice"])) ?? []) : []
        }
        defer { TagFilter.lookup = nil }
        let all = try searcher.search("tag:invoice", queryVector: nil, limit: nil)
        #expect(all.count == 150)
        #expect(names(all).first == "invoice-149.txt" && names(all).last == "invoice-000.txt")
        #expect(try searcher.search("tag:invoice", queryVector: nil, limit: 120).count == 120)
    }
}

/// The category counts Settings and the pills show (`Searcher.liveTagCounts`).
@Suite struct LiveTagCountsTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawCounts-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func fixture() throws -> (Searcher, URL) {
        let root = URL(fileURLWithPath: FolderSelection.realPath(folder.path)).appendingPathComponent("files")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bills"), withIntermediateDirectories: true)
        try Data("Invoice A".utf8).write(to: root.appendingPathComponent("bills/a.txt"))
        try Data("Invoice B".utf8).write(to: root.appendingPathComponent("b.txt"))
        let store = try IndexStore(directory: folder.appendingPathComponent("index"))
        let embedder = FakeEmbedder()
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })
        _ = try indexer.sync([root])
        try indexer.run()
        return (try Searcher(store: store), root)
    }

    @Test func onlyIndexedFilesInsideTheFoldersCount() throws {
        let (searcher, root) = try fixture()
        let a = root.appendingPathComponent("bills/a.txt").path, b = root.appendingPathComponent("b.txt").path
        let gone = root.appendingPathComponent("deleted.txt").path   // a tag row for a file the index doesn't have
        let tagged = ["Invoice": Set([a, b, gone]), "Receipt": Set([gone])]
        #expect(try searcher.liveTagCounts(tagged, roots: [root.path]) == ["Invoice": 2, "Receipt": 0])
        // Only the bills folder is searched: b.txt is outside it.
        #expect(try searcher.liveTagCounts(tagged, roots: [root.appendingPathComponent("bills").path])["Invoice"] == 1)
    }

    @Test func scopeAndKindsNarrowTheCounts() throws {
        let (searcher, root) = try fixture()
        let tagged = ["Invoice": Set([root.appendingPathComponent("bills/a.txt").path, root.appendingPathComponent("b.txt").path])]
        let bills = SearchScope(pathPrefixes: [root.appendingPathComponent("bills").path])
        #expect(try searcher.liveTagCounts(tagged, roots: [root.path], scope: bills)["Invoice"] == 1)
        #expect(try searcher.liveTagCounts(tagged, roots: [root.path], scope: SearchScope(modified: 0..<1))["Invoice"] == 0)
        #expect(try searcher.liveTagCounts(tagged, roots: [root.path], kinds: [.pdf])["Invoice"] == 0)
    }

    @Test func fiveThousandTaggedPathsCountQuickly() throws {
        let (searcher, root) = try fixture()
        var paths = Set((0..<5000).map { root.appendingPathComponent("gone-\($0).pdf").path })
        paths.insert(root.appendingPathComponent("b.txt").path)
        let start = Date()
        let counts = try searcher.liveTagCounts(["Invoice": paths], roots: [root.path])
        #expect(counts["Invoice"] == 1)
        #expect(Date().timeIntervalSince(start) < 1)
    }
}

import Foundation
import Testing
@testable import NookshawKit

/// Tags as search filters: `tag:` tokens, alone or with words, over a small real index; and with AI off (no lookup) a
/// `tag:` token is an ordinary word, as before. Serialized: the lookup is the process's.
@Suite(.serialized) struct TagFilterTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawTags-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    @Test func tokensAreSplitFromTheWords() {
        #expect(TagQuery.split("tag:invoice stripe").text == "stripe")
        #expect(TagQuery.split("tag:invoice stripe").tags == ["invoice"])
        #expect(TagQuery.split("stripe tag:\"Meeting notes\" march TAG:meeting-notes").tags == ["Meeting notes"])
        #expect(TagQuery.split("stripe tag:\"Meeting notes\" march").text == "stripe march")
        #expect(TagQuery.split("no tags here").tags.isEmpty)
        #expect(TagQuery.matches("meeting notes", "Meeting notes") && TagQuery.matches("personal_document", "Personal document"))
        #expect(TagQuery.removing("invoice", from: "tag:Invoice stripe tag:tax") == "stripe tag:tax")
        #expect(TagQuery.adding("Meeting notes", to: "budget") == "tag:\"Meeting notes\" budget")
        #expect(TagQuery.adding("Invoice", to: "tag:invoice x") == "tag:invoice x")
    }

    /// Three invoices-or-not with "stripe" in two of them, and the AI store's tags.
    func fixture() async throws -> (Searcher, AIStore, URL) {
        let files = URL(fileURLWithPath: FolderSelection.realPath(folder.path)).appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("Invoice from Stripe for September hosting.".utf8).write(to: files.appendingPathComponent("stripe-invoice.txt"))
        try Data("Stripe payout report, nothing owed.".utf8).write(to: files.appendingPathComponent("stripe-report.txt"))
        try Data("Invoice from the plumber for the boiler.".utf8).write(to: files.appendingPathComponent("plumber.txt"))
        let store = try IndexStore(directory: folder.appendingPathComponent("index"))
        let embedder = FakeEmbedder()
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })
        _ = try indexer.sync([files])
        try indexer.run()
        let ai = try AIStore(directory: folder.appendingPathComponent("ai"))
        try ai.setBatchTags(["Invoice"], for: files.appendingPathComponent("stripe-invoice.txt").path)
        try ai.setBatchTags(["Invoice", "Receipt"], for: files.appendingPathComponent("plumber.txt").path)
        return (try Searcher(store: store), ai, files)
    }

    func lookup(_ ai: AIStore) -> TagFilter.Lookup {
        { typed in
            let set = (try? ai.categories()) ?? []
            let names = typed.compactMap { tag in set.first { TagQuery.matches(tag, $0) } }
            guard names.count == typed.count else { return [] }
            return (try? ai.paths(taggedWith: names)) ?? []
        }
    }

    @Test func aTagFilterWithTextReturnsOnlyTaggedMatches() async throws {
        let (searcher, ai, _) = try await fixture()
        TagFilter.lookup = lookup(ai)
        defer { TagFilter.lookup = nil }
        let plain = try searcher.search("stripe", queryVector: nil)
        #expect(Set(plain.map { ($0.path as NSString).lastPathComponent }) == ["stripe-invoice.txt", "stripe-report.txt"])
        let filtered = try searcher.search("tag:invoice stripe", queryVector: FakeEmbedder.vector(for: "stripe"))
        #expect(filtered.map { ($0.path as NSString).lastPathComponent } == ["stripe-invoice.txt"])
        // Two tags: files with both.
        let both = try searcher.search("tag:invoice tag:receipt boiler", queryVector: nil)
        #expect(both.map { ($0.path as NSString).lastPathComponent } == ["plumber.txt"])
        // A tag that's no category finds nothing.
        #expect(try searcher.search("tag:holidays stripe", queryVector: nil).isEmpty)
    }

    @Test func aTagAloneListsItsFiles() async throws {
        let (searcher, ai, _) = try await fixture()
        TagFilter.lookup = lookup(ai)
        defer { TagFilter.lookup = nil }
        let hits = try searcher.search("tag:Invoice", queryVector: nil)
        #expect(Set(hits.map { ($0.path as NSString).lastPathComponent }) == ["stripe-invoice.txt", "plumber.txt"])
        #expect(try searcher.search("tag:invoice", queryVector: nil, kinds: [.pdf]).isEmpty)
    }

    @Test func removingATagTakesTheItemOutOfTheFilter() async throws {
        let (searcher, ai, files) = try await fixture()
        TagFilter.lookup = lookup(ai)
        defer { TagFilter.lookup = nil }
        try ai.removeTag("Invoice", from: files.appendingPathComponent("plumber.txt").path)
        let hits = try searcher.search("tag:invoice", queryVector: nil)
        #expect(hits.map { ($0.path as NSString).lastPathComponent } == ["stripe-invoice.txt"])
        #expect(try ai.tags(of: files.appendingPathComponent("plumber.txt").path) == ["Receipt"])
    }

    @Test func withAIOffATagTokenIsAnOrdinaryWord() async throws {
        let (searcher, _, _) = try await fixture()
        TagFilter.lookup = nil
        let hits = try searcher.search("tag:invoice stripe", queryVector: nil)
        // Exactly what the same words gave before the hook: "tag" and "invoice" and "stripe" as words.
        let words = try searcher.search("tag invoice stripe", queryVector: nil)
        #expect(hits.map(\.path) == words.map(\.path))
    }

    @Test func categoriesCanBeAddedRenamedAndRemoved() throws {
        let ai = try AIStore(directory: folder.appendingPathComponent("ai2"))
        try ai.addCategory("Tax")
        #expect(throws: AIStore.CategoryProblem.exists("Tax")) { try ai.addCategory("tax") }
        #expect(throws: AIStore.CategoryProblem.empty) { try ai.addCategory("  ") }
        #expect(throws: AIStore.CategoryProblem.comma) { try ai.addCategory("Bills, utilities") }
        #expect(throws: AIStore.CategoryProblem.comma) { try ai.renameCategory("Tax", to: "Tax\nreturns") }
        try ai.setBatchTags(["Tax"], for: "/a.pdf")
        try ai.renameCategory("Tax", to: "Taxes")
        #expect(try ai.tags(of: "/a.pdf") == ["Taxes"])
        #expect(try ai.categories().last == "Taxes")
        try ai.removeCategory("Taxes")
        #expect(try ai.tags(of: "/a.pdf").isEmpty)
        #expect(!(try ai.categories()).contains("Taxes"))
    }
}

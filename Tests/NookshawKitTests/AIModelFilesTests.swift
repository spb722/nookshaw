import Foundation
import Testing
@testable import NookshawKit

/// The AI model as a second pinned entry next to the search model's: its own files, never part of the first-launch
/// download, checked by size and SHA-256 before it gets its name, and removable without touching the search model.
@Suite struct AIModelFilesTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawAIModel-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func touch(_ name: String, _ content: Data = Data()) throws {
        try content.write(to: folder.appendingPathComponent(name))
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    @Test func theAIModelIsItsOwnPinnedEntry() {
        #expect(ModelFiles.embedding.files == ModelFiles.all)
        #expect(ModelFiles.embedding.totalBytes == ModelFiles.totalBytes)
        #expect(!ModelFiles.embedding.isPlaceholder)
        #expect(ModelFiles.ai.id == "ai" && ModelFiles.ai.files == [ModelFiles.aiFile])
        #expect(Set(ModelFiles.ai.files.map(\.name)).isDisjoint(with: ModelFiles.all.map(\.name)))
        #expect(ModelFiles.aiFile.url.absoluteString.contains("/\(ModelFiles.aiRepository)/resolve/\(ModelFiles.aiRevision)/"))
        #expect(ModelFiles.text.url.absoluteString
                == "https://huggingface.co/\(ModelFiles.repository)/resolve/\(ModelFiles.revision)/\(ModelFiles.text.name)")
        // Task 2.2 chose the model: a real entry now, so Settings → AI offers its Download.
        #expect(!ModelFiles.ai.isPlaceholder)
        #expect(ModelFiles.aiRevision.count == 40 && ModelFiles.aiFile.sha256.count == 64)
    }

    /// The downloaded model, when there is one: $NOOKSHAW_AI_MODEL, the evaluation's copy in the checkout's
    /// .dev/ai-models, or the Hugging Face cache. Never the app's own Models folder.
    static let downloadedAIModel: URL? = {
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["NOOKSHAW_AI_MODEL"].map { URL(fileURLWithPath: $0) },
                          checkout.appendingPathComponent(".dev/ai-models/\(ModelFiles.aiFile.name)"),
                          ModelFiles.cachedCopy(of: ModelFiles.aiFile)]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    /// The pinned size and SHA-256 are the real file's (hashing 2.5 GB takes a few seconds).
    @Test(.enabled(if: downloadedAIModel != nil, "needs the AI model in .dev/ai-models or NOOKSHAW_AI_MODEL"))
    func thePinnedChecksumMatchesTheDownloadedModel() throws {
        let url = try #require(Self.downloadedAIModel)
        #expect(FileFetcher.size(of: url) == ModelFiles.aiFile.bytes)
        #expect(try ModelFiles.sha256(of: url) == ModelFiles.aiFile.sha256)
    }

    @Test func theFirstLaunchDownloadNeverIncludesTheAIModel() throws {
        #expect(ModelFiles.missing(in: folder) == ModelFiles.all)
        #expect(!ModelFiles.missing(in: folder).contains(ModelFiles.aiFile))
        for file in ModelFiles.all { try touch(file.name) }
        #expect(ModelFiles.missing(in: folder).isEmpty)   // the search model is complete without the AI model
        #expect(!ModelFiles.ai.isInstalled(in: folder))
    }

    @Test func installChecksSizeAndChecksum() throws {
        let content = Data("a small model".utf8)
        try touch("reference", content)
        let file = ModelFiles.File(name: "tiny.gguf", bytes: Int64(content.count),
                                   sha256: try ModelFiles.sha256(of: folder.appendingPathComponent("reference")),
                                   repository: "test/tiny", revision: "1")
        try touch("tiny.gguf.partial", Data("a small modeL".utf8))   // right size, wrong bytes
        #expect(!ModelFiles.install(folder.appendingPathComponent("tiny.gguf.partial"), as: file, in: folder))
        #expect(!exists("tiny.gguf") && !exists("tiny.gguf.partial"))
        try touch("tiny.gguf.partial", Data("short".utf8))                   // wrong size
        #expect(!ModelFiles.install(folder.appendingPathComponent("tiny.gguf.partial"), as: file, in: folder))
        #expect(!exists("tiny.gguf"))
        try touch("tiny.gguf.partial", content)
        #expect(ModelFiles.install(folder.appendingPathComponent("tiny.gguf.partial"), as: file, in: folder))
        #expect(exists("tiny.gguf") && !exists("tiny.gguf.partial"))
    }

    @Test func removeDeletesOnlyThatModel() throws {
        try touch(ModelFiles.aiFile.name)
        try touch(ModelFiles.aiFile.name + ".partial")
        try touch(ModelFiles.text.name)
        #expect(ModelFiles.ai.isInstalled(in: folder))
        try ModelFiles.ai.remove(from: folder)
        #expect(!ModelFiles.ai.isInstalled(in: folder))
        #expect(!exists(ModelFiles.aiFile.name + ".partial"))
        #expect(exists(ModelFiles.text.name))
        try ModelFiles.ai.remove(from: folder)   // nothing left: fine
    }
}

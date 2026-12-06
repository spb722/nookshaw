import Foundation
import Testing
@testable import NookshawKit

/// The categorize batch with `FakeLLM`: saved progress that a resumed batch continues after a quit, cancel keeping the
/// tags given, only categories of the set given, changed files done again, and a local batch waiting for power.
@Suite struct CategorizeBatchTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawBatch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    final class Files: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: BatchItem] = [:]
        init(_ count: Int) {
            for index in 1...count { set("/files/\(index).txt", mtime: 1) }
        }
        func set(_ path: String, mtime: Double) {
            lock.withLock { items[path] = BatchItem(path: path, mtime: mtime, size: 10) }
        }
        func remove(_ path: String) { lock.withLock { items[path] = nil } }
        func current(_ path: String) -> BatchItem? { lock.withLock { items[path] } }
        var all: [BatchItem] { lock.withLock { items.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } } }
    }

    func runner(_ store: AIStore, _ job: BatchJob, _ files: Files, _ fake: FakeLLM,
                power: @escaping @Sendable () -> String? = { nil }, wait: @escaping @Sendable () async -> Void = {},
                progress: Recorder<CategorizeBatch.Progress> = Recorder()) throws -> CategorizeBatch {
        CategorizeBatch(store: store, job: job, provider: fake, categories: try store.categories(),
                        text: { [TextPiece("Text of \(($0 as NSString).lastPathComponent)")] },
                        current: { files.current($0) }, powerBlock: power, waitForPower: wait,
                        onProgress: { progress.add($0) })
    }

    @Test func aBatchTagsEachItemOnceWithOneCallEach() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(3)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let fake = FakeLLM(replies: ["Invoice, Receipt"])
        let progress = Recorder<CategorizeBatch.Progress>()
        let status = try await runner(store, job, files, fake, progress: progress).run()
        #expect(status == .done)
        #expect(fake.requests.count == 3)
        #expect(try store.tags(of: "/files/2.txt") == ["Invoice", "Receipt"])
        #expect(try store.counts(job.id) == BatchCounts(total: 3, done: 3))
        #expect(try store.job(job.id)?.state == .done)
        #expect(progress.values.last?.status == .done && progress.values.last?.counts.done == 3)
        // The prompt carries the set and the file.
        #expect(fake.requests[0][1].content.contains("- Meeting notes") && fake.requests[0][1].content.contains("1.txt"))
    }

    @Test func resumeAfterAQuitSkipsWhatWasDone() async throws {
        let files = Files(6)
        var jobID: Int64 = 0
        do {
            let store = try AIStore(directory: folder)
            let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
            jobID = job.id
            // The app quits while the third item's answer streams: two are saved, the third isn't.
            let fake = FakeLLM(replies: ["Contract", "Contract", "Contract and more words that take a while"])
            fake.delay = 0.03
            let batch = try runner(store, job, files, fake, progress: Recorder())
            let task = batch.start()
            try await waitFor { (try store.counts(job.id)).done >= 2 }
            try await Task.sleep(nanoseconds: 50_000_000)
            task.cancel()   // as a quit cuts it off: no Pause, no Cancel
            _ = await task.value
        }
        // A new launch: the store from disk, Resume.
        let store = try AIStore(directory: folder)
        let job = try #require(try store.unfinishedJob())
        #expect(job.id == jobID)
        #expect(try store.counts(job.id).done == 2)
        let fake = FakeLLM(replies: ["Meeting notes"])
        let status = try await runner(store, job, files, fake).run()
        #expect(status == .done)
        #expect(fake.requests.count == 4)   // only the remaining four
        #expect(try store.tags(of: "/files/1.txt") == ["Contract"])
        #expect(try store.tags(of: "/files/6.txt") == ["Meeting notes"])
        #expect(try store.unfinishedJob() == nil)
    }

    @Test func cancelStopsPromptlyAndKeepsTheTags() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(10)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let fake = FakeLLM(replies: ["Invoice, and, a, few, more, words, streamed, slowly"])
        fake.delay = 0.02
        let batch = try runner(store, job, files, fake)
        let task = batch.start()
        try await waitFor { (try store.counts(job.id)).done >= 2 }
        let asked = Date()
        batch.cancel()
        #expect(await task.value == .cancelled)
        #expect(Date().timeIntervalSince(asked) < 1)
        let counts = try store.counts(job.id)
        #expect(counts.done >= 2 && counts.done < 10)
        #expect(try store.tags(of: "/files/1.txt") == ["Invoice"])
        #expect(try store.job(job.id)?.state == .cancelled)
        #expect(try store.unfinishedJob() == nil)   // nothing to resume
    }

    @Test func onlyCategoriesOfTheSetAreGiven() async throws {
        let store = try AIStore(directory: folder)
        try store.addCategory("Tax")
        let files = Files(3)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let fake = FakeLLM(replies: ["tax, Holiday photos", "Banana", "INVOICE,  Tax."])
        _ = try await runner(store, job, files, fake).run()
        #expect(try store.tags(of: "/files/1.txt") == ["Tax"])         // "Holiday photos" isn't in the set
        #expect(try store.tags(of: "/files/2.txt").isEmpty)            // nothing in the set: failed, no tag
        #expect(try store.tags(of: "/files/3.txt") == ["Invoice", "Tax"])
        #expect(try store.counts(job.id) == BatchCounts(total: 3, done: 2, failed: 1))
        #expect(try store.tagCounts() == ["Tax": 2, "Invoice": 1])
    }

    @Test func changedFilesAreDoneAgainAndGoneOnesSkipped() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(3)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        _ = try await runner(store, job, files, FakeLLM(replies: ["Receipt"])).run()
        files.set("/files/2.txt", mtime: 99)   // edited since
        files.remove("/files/3.txt")
        try store.setJobState(job.id, .paused)
        let fake = FakeLLM(replies: ["Invoice"])
        _ = try await runner(store, job, files, fake).run()
        #expect(fake.requests.count == 1)
        #expect(try store.tags(of: "/files/2.txt") == ["Invoice"])
        #expect(try store.tags(of: "/files/1.txt") == ["Receipt"])
        // A new batch over the same files leaves out those done and unchanged.
        files.set("/files/4.txt", mtime: 1)
        #expect(try store.alreadyCategorized(files.all) == ["/files/1.txt", "/files/2.txt"])
    }

    @Test func aLocalBatchWaitsForPowerAndGoesOn() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(2)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let unplugged = Flag(true)
        let fake = FakeLLM(replies: ["Code"])
        let progress = Recorder<CategorizeBatch.Progress>()
        let batch = try runner(store, job, files, fake, power: { unplugged.value ? AIPowerRules.onBattery : nil },
                               wait: { try? await Task.sleep(nanoseconds: 20_000_000) }, progress: progress)
        let task = batch.start()
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(fake.requests.isEmpty)
        #expect(progress.values.last?.status == .waiting("on battery"))
        unplugged.value = false   // plugged in again
        #expect(await task.value == .done)
        #expect(fake.requests.count == 2)
    }

    @Test func repeatedModelErrorsStopTheBatchToResumeLater() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(6)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Broken", items: files.all)
        let broken = BrokenLLM()
        let batch = CategorizeBatch(store: store, job: job, provider: broken, categories: try store.categories(),
                                    text: { _ in [TextPiece("text")] }, current: { files.current($0) })
        let status = await batch.run()
        #expect(status == .failed("AI model error: helper crashed"))
        #expect(broken.calls == CategorizeBatch.errorsInARow)
        #expect(try store.counts(job.id).failed == CategorizeBatch.errorsInARow - 1)
        #expect(try store.unfinishedJob()?.id == job.id)   // still there to resume
        // Resumed with a working model, the files that failed are tried again.
        let fake = FakeLLM(replies: ["Invoice"])
        let resumed = CategorizeBatch(store: store, job: job, provider: fake, categories: try store.categories(),
                                      text: { _ in [TextPiece("text")] }, current: { files.current($0) })
        #expect(await resumed.run() == .done)
        #expect(fake.requests.count == 6)
        #expect(try store.counts(job.id) == BatchCounts(total: 6, done: 6))
    }

    @Test func pausingABatchLeavesOtherRequestsOnTheSameModelAlone() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(3)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let fake = FakeLLM(replies: ["Invoice, a, b, c, d, e, f, g"])
        fake.delay = 0.02
        let batch = try runner(store, job, files, fake)
        let task = batch.start()
        // An Ask the user started on the same model, streaming while the batch is paused.
        let ask = Task { () -> Int in
            var pieces = 0
            for try await _ in fake.generate([.user("question")], maxTokens: 100, temperature: 0) { pieces += 1 }
            return pieces
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        batch.pause()
        #expect(await task.value == .paused)
        #expect(try await ask.value == 8)   // it finished, not cut off
    }

    @Test func pauseKeepsTheJobToResume() async throws {
        let store = try AIStore(directory: folder)
        let files = Files(5)
        let job = try store.createJob(scope: BatchScope(folders: ["/files"]), provider: "Fake", items: files.all)
        let fake = FakeLLM(replies: ["Other, and, a, few, more, words, streamed, slowly"])
        fake.delay = 0.02
        let batch = try runner(store, job, files, fake)
        let task = batch.start()
        try await waitFor { (try store.counts(job.id)).done >= 1 }
        batch.pause()
        #expect(await task.value == .paused)
        #expect(try store.unfinishedJob()?.state == .paused)
        let rest = FakeLLM(replies: ["Other"])
        #expect(try await runner(store, job, files, rest).run() == .done)
        #expect(try store.counts(job.id).done == 5)
    }
}

/// Waits until `done` holds, failing the test after 10 s rather than hanging it.
func waitFor(_ done: () throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(10)
    while try !done() {
        guard Date() < deadline else {
            Issue.record("timed out waiting")
            return
        }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A model that fails every request, as a crashed helper does.
final class BrokenLLM: LLMProvider, @unchecked Sendable {
    let label = "Broken"
    let contextTokens = 8192
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func countTokens(_ text: String) async throws -> Int { Chunker.estimateTokens(text) }
    func cancel() {}
    func generate(_ messages: [ChatMessage], maxTokens: Int, temperature: Double) -> AsyncThrowingStream<String, Error> {
        lock.withLock { count += 1 }
        return AsyncThrowingStream { $0.finish(throwing: LLMError.failed("helper crashed")) }
    }
}

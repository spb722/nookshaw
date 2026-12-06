import AppKit
import NookshawKit
import IOKit.ps

/// Every AI action, in one place, taking plain values: Ask, Summarize, Check, the categorize batch and smart rename.
/// The windows and menus call these, and `add-terminal-commands` will call the same ones (`nook ask` …), so the rules
/// hold whoever asks: AI must be on, a local model follows the power rules, a cloud one shows the disclosure first and
/// sends nothing until the user confirms (`AIController.provider(for:)`). Nothing here runs on its own.
/// Each public call checks the switch itself, even those that only read or write `ai.sqlite` (tags, rename undo, a
/// paused batch): a window left open, or a later caller, can't touch AI data or a model once AI is off.
final class AIActions {
    private unowned let app: AppController
    private unowned let ai: AIController
    /// Debug runs only (`-debugAISample`): Ask answers from these passages instead of the index's.
    var debugPassages: [AskPassage]?
    /// Debug runs only: an item's text, instead of the index's.
    var debugText: [String: [TextPiece]] = [:]

    init(app: AppController, ai: AIController) {
        self.app = app
        self.ai = ai
    }

    enum Failure: Error, CustomStringConvertible {
        /// No model: AI off, the model missing, too hot, or the disclosure declined. Nothing was sent.
        case noModel(String)
        case failed(String)

        var description: String {
            switch self {
            case .noModel(let why), .failed(let why): why
            }
        }
    }

    private func provider(for items: [String], batchCount: Int? = nil,
                          canPrompt: Bool = true) async -> Result<any LLMProvider, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard let provider = await ai.provider(for: items, batchCount: batchCount, canPrompt: canPrompt) else {
            return .failure(.noModel(ai.lastProblem ?? AIError.declined.description))
        }
        // Stopped (or the window closed) while the disclosure or the power warning was up: no request at all.
        guard !Task.isCancelled else { return .failure(.noModel(AIError.declined.description)) }
        return .success(provider)
    }

    // MARK: Ask your files

    /// The passages search finds for `question`: the top hits, at most two a file (`Ask.passages`).
    func passages(for question: String) async -> [AskPassage] {
        guard ai.isOn else { return [] }
        if let debugPassages { return debugPassages }
        let engine = app.engine
        let vector = await engine.embedForAsk(question)
        let hits = await engine.search(question, vector: vector, prefixLast: false, limit: 24)
        // The texts first (the index is read off the main thread), then the passages from them.
        var segments: [Int64: SegmentText] = [:]
        var files: [String: SegmentText] = [:]
        for hit in hits.prefix(Ask.maxPassages * 2) {
            if let text = await engine.segmentText(id: hit.segmentID) {
                segments[hit.segmentID] = text
            } else if files[hit.path] == nil, let first = await engine.segmentTexts(ofFile: hit.path).first {
                files[hit.path] = first
            }
        }
        return Ask.passages(from: hits, segmentText: { segments[$0] }, fileText: { files[$0] })
    }

    /// Ask your files. `onText` gets the answer so far as it streams. With no passages it's "Not found" at once:
    /// no model is made or asked, and nothing is disclosed because nothing would be sent. `canPrompt` false (the
    /// terminal) shows no alert in the app: a power warning or a disclosure fails the request with its reason instead.
    func ask(_ question: String, passages found: [AskPassage]? = nil, canPrompt: Bool = true,
             onText: @escaping @MainActor (String) -> Void = { _ in }) async -> Result<AskAnswer, Failure> {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        let passages = if let found { found } else { await passages(for: question) }
        log("ai: ask, \(passages.count) passages")
        guard !passages.isEmpty else {
            return .success(Ask.answer("", passages: [], provider: nil))
        }
        let provider: any LLMProvider
        switch await self.provider(for: Ask.files(of: passages).map { ($0 as NSString).lastPathComponent },
                                   canPrompt: canPrompt) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        let sink = MainSink(onText)
        do {
            return .success(try await Ask.run(question, passages: passages, provider: provider) { sink.send($0) })
        } catch {
            log("ai: ask: \(error)")
            return .failure(.failed("\(error)"))
        }
    }

    // MARK: Summarize

    /// A file's text from the index (or the debug text), in reading order.
    func pieces(of path: String, kind: FileKind) async -> [TextPiece] {
        if let text = debugText[path] { return text }
        return await app.engine.segmentTexts(ofFile: path, code: kind == .code).map(\.piece)
    }

    /// Summarize a search result. A file without text says so and calls no model.
    func summarize(file path: String, kind: FileKind, onProgress: @escaping @MainActor (SummaryProgress) -> Void = { _ in },
                   onText: @escaping @MainActor (String) -> Void = { _ in }) async -> Result<SummaryResult, Failure> {
        let pieces = await pieces(of: path, kind: kind)
        return await summarize(name: (path as NSString).lastPathComponent, pieces: pieces, onProgress: onProgress,
                               onText: onText)
    }

    /// Summarize a clipboard item (the clipboard window's Summarize): its text, else the words read in its picture
    /// (`ClipText.summaryText`), under a title such as "Clipboard item, 10:42". An item without text gets the no-text
    /// answer and asks no model. Only the local model: with a cloud provider it's refused before anything is read or
    /// disclosed, since clips never leave the Mac (`ClipText.summaryRefusal`).
    func summarize(clip: ClipRecord, title: String,
                   onProgress: @escaping @MainActor (SummaryProgress) -> Void = { _ in },
                   onText: @escaping @MainActor (String) -> Void = { _ in }) async -> Result<SummaryResult, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        if let refusal = ClipText.summaryRefusal(ai.config.provider) {
            log("ai: summarize a clip: refused (cloud provider)")
            return .failure(.noModel(refusal))
        }
        return await summarize(text: ClipText.summaryText(clip) ?? "", title: title, onProgress: onProgress,
                               onText: onText)
    }

    /// Summarize plain text under `title`.
    func summarize(text: String, title: String, onProgress: @escaping @MainActor (SummaryProgress) -> Void = { _ in },
                   onText: @escaping @MainActor (String) -> Void = { _ in }) async -> Result<SummaryResult, Failure> {
        await summarize(name: title, pieces: [TextPiece(text)], onProgress: onProgress, onText: onText)
    }

    private func summarize(name: String, pieces: [TextPiece], onProgress: @escaping @MainActor (SummaryProgress) -> Void,
                           onText: @escaping @MainActor (String) -> Void) async -> Result<SummaryResult, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard pieces.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            log("ai: summarize \(name): no text")
            return .success(.nothingToSummarize)
        }
        let provider: any LLMProvider
        switch await self.provider(for: [name]) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        let (progress, text) = (MainSink(onProgress), MainSink(onText))
        let power = PowerGate(ai)
        do {
            return .success(try await Summarize.run(name: name, pieces: pieces, provider: provider,
                                                    mustStop: { await power.refusal() },
                                                    onProgress: { progress.send($0) }, onText: { text.send($0) }))
        } catch {
            log("ai: summarize: \(error)")
            return .failure(.failed("\(error)"))
        }
    }

    // MARK: Check a file

    func check(file path: String, kind: FileKind, question: String,
               onProgress: @escaping @MainActor (_ part: Int, _ of: Int) -> Void = { _, _ in }) async -> Result<CheckResult, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        let name = (path as NSString).lastPathComponent
        var segments: [SegmentText] = []
        if debugText[path] == nil { segments = await app.engine.segmentTexts(ofFile: path, code: kind == .code) }
        let pieces = debugText[path] ?? segments.map(\.piece)
        guard !pieces.isEmpty else {
            return .success(.notFound())
        }
        let provider: any LLMProvider
        switch await self.provider(for: [name]) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        let progress = MainSink { (part: (Int, Int)) in onProgress(part.0, part.1) }
        let segment = segments.first?.kind ?? (kind == .pdf ? .page : .chunk)
        let power = PowerGate(ai)
        do {
            return .success(try await Check.run(question, name: name, pieces: pieces, kind: kind, segment: segment,
                                                provider: provider, mustStop: { await power.refusal() }) {
                progress.send(($0, $1))
            })
        } catch {
            log("ai: check: \(error)")
            return .failure(.failed("\(error)"))
        }
    }

    // MARK: Categorize

    struct CategorizePlan {
        let scope: BatchScope
        /// What the batch will do: new files, and files changed since an earlier batch did them.
        let items: [BatchItem]
        /// Files in the scope an earlier batch already did, unchanged: left out.
        let alreadyDone: Int
    }

    /// What a batch over `scope` would cover, counted before anything starts.
    func planCategorize(_ scope: BatchScope) async -> CategorizePlan {
        let files = await app.engine.indexedFiles(under: scope.folders, kinds: scope.kinds.map(Set.init))
        let items = files.map(\.item)
        let done = (try? ai.store.open()?.alreadyCategorized(items)) ?? []
        // TODO(add-clipboard-history): with `scope.clipboard`, the clipboard's items join the plan here (their text
        // as the item's text, a path-like key such as "clipboard:<id>" for the tags).
        return CategorizePlan(scope: scope, items: items.filter { !done.contains($0.path) }, alreadyDone: done.count)
    }

    /// Starts a batch the user chose: the count and provider are confirmed first (for a cloud provider by the
    /// disclosure, which names both), then one item at a time. Nil when declined or there's nothing to do.
    func startCategorize(_ plan: CategorizePlan, confirm: (Int, String) -> Bool) async -> Result<CategorizeBatch, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard !plan.items.isEmpty else { return .failure(.failed("Nothing to categorize in that scope")) }
        guard let store = ai.store.open() else { return .failure(.failed("Can't open ai.sqlite")) }
        if !ai.config.provider.isCloud || ai.debugProvider != nil {
            guard confirm(plan.items.count, ai.providerLabel) else { return .failure(.noModel(AIError.declined.description)) }
        }
        let provider: any LLMProvider
        switch await self.provider(for: [], batchCount: plan.items.count) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        do {
            let job = try store.createJob(scope: plan.scope, provider: provider.label, items: plan.items)
            log("ai: categorize batch \(job.id): \(plan.items.count) items with \(provider.label)")
            return .success(try batch(job, store: store, provider: provider))
        } catch {
            return .failure(.failed("\(error)"))
        }
    }

    /// Resumes a paused (or cut off) batch: only the items still to do, and those changed since they were done.
    func resumeCategorize(_ job: BatchJob) async -> Result<CategorizeBatch, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard let store = ai.store.open() else { return .failure(.failed("Can't open ai.sqlite")) }
        let pending = (try? store.counts(job.id).pending) ?? 0
        let provider: any LLMProvider
        switch await self.provider(for: [], batchCount: max(1, pending)) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        do {
            return .success(try batch(job, store: store, provider: provider))
        } catch {
            return .failure(.failed("\(error)"))
        }
    }

    private func batch(_ job: BatchJob, store: AIStore, provider: any LLMProvider) throws -> CategorizeBatch {
        let engine = app.engine
        let debugText = debugText
        let power = PowerGate(ai)
        return CategorizeBatch(
            // The local model at utility QoS for a batch (design §11); the same helper, so no second model in memory.
            store: store, job: job, provider: (provider as? LocalLLM)?.forBatch ?? provider,
            categories: try store.categories(),
            text: { path in
                if let text = debugText[path] { return text }
                return await engine.segmentTexts(ofFile: path).map(\.piece)
            },
            current: { path in
                guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey,
                                                                                         .fileSizeKey]) else { return nil }
                return BatchItem(path: path, mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                 size: Int64(values.fileSize ?? 0))
            },
            powerBlock: { await power.block() },
            waitForPower: { await power.waitForChange() },
            onProgress: { [weak categorizer = ai.categorizer] progress in
                DispatchQueue.main.async { categorizer?.progressed(progress) }
            })
    }

    func pausedBatch() -> BatchJob? {
        guard ai.isOn else { return nil }
        return try? ai.store.open()?.unfinishedJob()
    }

    // MARK: Smart rename

    /// A suggested name for each file (nil where the model gave nothing usable), one request each, after one
    /// disclosure for them all. Nothing is renamed.
    func suggestNames(_ files: [URL], onEach: @escaping @MainActor (URL, String?) -> Void) async -> Result<Void, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard !files.isEmpty else { return .success(()) }
        let provider: any LLMProvider
        switch await self.provider(for: files.map(\.lastPathComponent)) {
        case .success(let made): provider = made
        case .failure(let failure): return .failure(failure)
        }
        var taken = Set<String>()
        for url in files {
            if Task.isCancelled { break }
            let kind = Self.kind(of: url)
            let pieces = await pieces(of: url.path, kind: kind)
            let folder = url.deletingLastPathComponent()
            let already = taken
            let name = try? await SuggestName.run(url: url, pieces: pieces, provider: provider) { candidate in
                // Names given to files before it in this list count as taken too, so two can't get the same one.
                already.contains(candidate.lowercased())
                    || FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path)
            }
            // Stopped mid-reply: a half name is no suggestion.
            if Task.isCancelled { break }
            if let name { taken.insert(name.lowercased()) }
            onEach(url, name)
        }
        return .success(())
    }

    /// Renames what the user confirmed (never anything else), journalled for Undo.
    func applyRenames(_ requests: [Renamer.Request]) -> Result<Renamer.Outcome, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard let store = ai.store.open() else { return .failure(.failed("Can't open ai.sqlite")) }
        do {
            let outcome = try Renamer.apply(requests, store: store)
            log("ai: renamed \(outcome.renamed.count), skipped \(outcome.skipped.count)")
            return .success(outcome)
        } catch {
            return .failure(.failed("\(error)"))
        }
    }

    /// Undoes rename batch `batch` (the newest when nil).
    func undoRenames(batch: Int64? = nil) -> Result<Renamer.Outcome, Failure> {
        guard ai.isOn else { return .failure(.noModel(AIError.off.description)) }
        guard let store = ai.store.open() else { return .failure(.failed("Can't open ai.sqlite")) }
        do {
            guard let batch = try batch ?? store.lastUndoableRenameBatch() else {
                return .failure(.failed("Nothing to undo"))
            }
            let outcome = try Renamer.undo(batch: batch, store: store)
            log("ai: undid rename batch \(batch): \(outcome.renamed.count) back, \(outcome.skipped.count) skipped")
            return .success(outcome)
        } catch {
            return .failure(.failed("\(error)"))
        }
    }

    func lastRenameBatch() -> Int64? {
        guard ai.isOn else { return nil }
        return try? ai.store.open()?.lastUndoableRenameBatch()
    }

    // MARK: Tags

    func tags(of path: String) -> [String] {
        guard ai.isOn else { return [] }
        return (try? ai.store.open()?.tags(of: path)) ?? []
    }

    func removeTag(_ tag: String, from path: String) {
        guard ai.isOn else { return }
        try? ai.store.open()?.removeTag(tag, from: path)
        log("ai: removed tag \(tag) from \((path as NSString).lastPathComponent)")
    }

    static func kind(of url: URL) -> FileKind {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "webp":
            url.lastPathComponent.hasPrefix("Screenshot") || url.lastPathComponent.hasPrefix("CleanShot")
                ? .screenshot : .image
        case "pdf": .pdf
        case "mp3", "m4a", "wav", "aac": .audio
        case "mov", "mp4", "m4v": .video
        default: .doc
        }
    }
}

/// `ai.sqlite`, opened the first time something asks for it (never at launch, never while AI is off), shared by the
/// actions on the main thread, a batch on its own task and search's tag filter on the search queue (`AIStore` locks).
nonisolated final class AIStoreHandle: @unchecked Sendable {
    let directory: URL
    private let lock = NSLock()
    private var store: AIStore?
    private var failed = false

    init(directory: URL) {
        self.directory = directory
    }

    func open() -> AIStore? {
        lock.withLock {
            if let store { return store }
            guard !failed else { return nil }
            do {
                store = try AIStore(directory: directory)
            } catch {
                failed = true
                log("ai: can't open \(directory.appendingPathComponent(AIStore.file).path): \(error)")
            }
            return store
        }
    }

    /// The tag filter's lookup (`TagFilter`): typed tags to categories (`TagQuery.matches`), then their files. A tag
    /// that's no category finds nothing.
    var tagLookup: TagFilter.Lookup {
        { [self] typed in
            guard let store = open(), let set = try? store.categories() else { return [] }
            let names = typed.compactMap { tag in set.first { TagQuery.matches(tag, $0) } }
            guard names.count == typed.count else { return [] }
            return (try? store.paths(taggedWith: names)) ?? []
        }
    }

    /// Every category, in Settings' order, with the paths tagged with it (stale ones too: `Engine.categoryCounts`
    /// counts only what the index still has).
    func taggedPaths() -> [(name: String, paths: Set<String>)] {
        guard let store = open(), let names = try? store.categories() else { return [] }
        return names.map { ($0, (try? store.paths(taggedWith: [$0])) ?? []) }
    }
}

/// Hands values from a model's stream (any thread) to the main thread, in order.
nonisolated final class MainSink<Value>: @unchecked Sendable {
    private let receive: (Value) -> Void

    @MainActor init(_ receive: @escaping @MainActor (Value) -> Void) {
        self.receive = { value in MainActor.assumeIsolated { receive(value) } }
    }

    func send(_ value: Value) {
        nonisolated(unsafe) let value = value
        DispatchQueue.main.async { self.receive(value) }
    }
}

/// A batch's power rules, read from the batch's task: why a local batch must wait now, and a wait that ends when the
/// power state may have changed: a thermal, Low Power Mode or power-source (charger) notification. Not
/// `AppController.powerChanged`: that fires only when the backfill's rule changes, which with "index on battery" on
/// misses the charger the batch waits for. A long fallback covers a notification that never comes.
nonisolated final class PowerGate: @unchecked Sendable {
    private unowned let ai: AIController

    @MainActor init(_ ai: AIController) {
        self.ai = ai
    }

    func block() async -> String? {
        await MainActor.run { ai.batchPowerBlock }
    }

    /// Why a long local Summarize or Check must stop between its parts (the Mac got very hot), or nil.
    func refusal() async -> String? {
        await MainActor.run { ai.localRefusal }
    }

    func waitForChange() async {
        let names = [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange]
        await withTaskGroup(of: Void.self) { group in
            for name in names {
                group.addTask {
                    for await _ in NotificationCenter.default.notifications(named: name) { return }
                }
            }
            group.addTask { await PowerSourceChange.next() }
            group.addTask { try? await Task.sleep(nanoseconds: 600_000_000_000) }
            await group.next()
            group.cancelAll()
        }
    }
}

/// The next power-source change (the charger plugged in or out), from IOKit's notification on the main run loop.
nonisolated final class PowerSourceChange: @unchecked Sendable {
    private var source: CFRunLoopSource?   // main thread only, like the rest
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    static func next() async {
        let change = PowerSourceChange()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { change.listen(continuation) }
            }
        } onCancel: {
            DispatchQueue.main.async { change.finish() }
        }
    }

    private func listen(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
        guard !done else { return finish() }   // cancelled before it started
        // Retained while registered; `finish` releases it.
        let me = Unmanaged.passRetained(self).toOpaque()
        guard let made = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerSourceChange>.fromOpaque(context).takeUnretainedValue().finish()
        }, me)?.takeRetainedValue() else {
            Unmanaged<PowerSourceChange>.fromOpaque(me).release()
            return   // no power-source notifications: the other wakes still come
        }
        source = made
        CFRunLoopAddSource(CFRunLoopGetMain(), made, .defaultMode)
    }

    /// Once, on the main thread: stops listening and ends the wait.
    private func finish() {
        done = true
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            self.source = nil
            Unmanaged.passUnretained(self).release()
        }
        continuation?.resume()
        continuation = nil
    }
}

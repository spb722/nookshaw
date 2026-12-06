import Foundation

/// The categorize batch: a one-time run the user started over the items they chose, one item and one model call at a
/// time. Each item's result is saved as it's done (`AIStore`), so the batch survives a quit and Resume goes on with what's
/// left; a file done that changed since is done again. Pause and Cancel stop the current call at once (the item stays
/// to do); Cancel keeps the tags given so far. A local batch waits while the power rules say so (`powerBlock`).
/// Only categories of the current set are ever given.
public final class CategorizeBatch: @unchecked Sendable {
    public enum Status: Sendable, Equatable {
        case running
        /// The power rules hold it (local model only): "Mac is warm", "on battery"…
        case waiting(String)
        case paused, cancelled, done
        case failed(String)

        public var title: String {
            switch self {
            case .running: "Running"
            case .waiting(let why): "Paused (\(why))"
            case .paused: "Paused"
            case .cancelled: "Cancelled"
            case .done: "Done"
            case .failed(let why): "Stopped: \(why)"
            }
        }
    }

    public struct Progress: Sendable, Equatable {
        public var counts: BatchCounts
        /// The item being done now.
        public var current: String?
        public var status: Status

        public init(counts: BatchCounts, current: String? = nil, status: Status) {
            self.counts = counts
            self.current = current
            self.status = status
        }
    }

    public let job: BatchJob
    /// Errors from the model on this many items in a row stop the batch (as paused, to resume later).
    static let errorsInARow = 3
    private let store: AIStore
    private let provider: any LLMProvider
    private let categories: [String]
    private let text: @Sendable (String) async -> [TextPiece]
    private let current: @Sendable (String) -> BatchItem?
    private let powerBlock: @Sendable () async -> String?
    private let waitForPower: @Sendable () async -> Void
    private let onProgress: @Sendable (Progress) -> Void
    private let lock = NSLock()
    private var stop: Status?
    private var task: Task<Status, Never>?

    /// `text`: an item's text (its file's pieces, in order). `current`: a file as it is now, nil when it's gone.
    /// `powerBlock`: why a local batch must wait now, or nil (always nil for a cloud provider). `waitForPower`: returns
    /// when that may have changed.
    public init(store: AIStore, job: BatchJob, provider: any LLMProvider, categories: [String],
                text: @escaping @Sendable (String) async -> [TextPiece], current: @escaping @Sendable (String) -> BatchItem?,
                powerBlock: @escaping @Sendable () async -> String? = { nil },
                waitForPower: @escaping @Sendable () async -> Void = {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                },
                onProgress: @escaping @Sendable (Progress) -> Void = { _ in }) {
        self.store = store
        self.job = job
        self.provider = provider
        self.categories = categories
        self.text = text
        self.current = current
        self.powerBlock = powerBlock
        self.waitForPower = waitForPower
        self.onProgress = onProgress
    }

    /// Runs it in a task of its own; `pause()` and `cancel()` end it.
    @discardableResult
    public func start() -> Task<Status, Never> {
        lock.withLock {
            if let task { return task }
            let made = Task { await self.run() }
            task = made
            return made
        }
    }

    /// Stops after the current call is cut short; the item stays to do. Resume is a new runner on the same job.
    public func pause() { halt(.paused) }

    /// Stops for good; the tags given so far stay.
    public func cancel() { halt(.cancelled) }

    private func halt(_ status: Status) {
        let running = lock.withLock { () -> Task<Status, Never>? in
            if stop == nil { stop = status }
            return task
        }
        // The task only: the provider is shared with the user's other actions (an Ask streaming now), and cancelling
        // the task ends this batch's own request.
        running?.cancel()
    }

    private var stopRequested: Status? { lock.withLock { stop } }

    public func run() async -> Status {
        do {
            try store.setJobState(job.id, .running)
            try store.redoChanged(job.id, current: current)
            let items = try store.pendingItems(job.id)
            var errors = 0
            report(nil, .running)
            for item in items {
                if let status = try await stopIfAsked() { return status }
                while let why = await powerBlock() {
                    report(nil, .waiting(why))
                    await waitForPower()
                    if let status = try await stopIfAsked() { return status }
                }
                guard let now = current(item.path) else {
                    try store.setItem(job.id, item, .skipped)
                    continue
                }
                report(item.path, .running)
                let picked: [String]
                do {
                    picked = try await categorize(now)
                } catch {
                    if let status = try await stopIfAsked() { return status }
                    if error is CancellationError { return try finish(.paused) }
                    // One file the model failed on doesn't stop the batch; a provider that's gone does.
                    if case LLMError.unavailable(let why) = error { return try finish(.failed(why)) }
                    // Nor does one odd file; three errors in a row mean the model is in trouble, not the files.
                    errors += 1
                    if errors >= Self.errorsInARow { return try finish(.failed("\(error)")) }
                    try store.setItem(job.id, now, .failed)
                    continue
                }
                errors = 0
                if picked.isEmpty {
                    try store.setItem(job.id, now, .failed)
                } else {
                    try store.setBatchTags(picked, for: item.path)
                    try store.setItem(job.id, now, .done)
                }
            }
            if let status = try await stopIfAsked() { return status }
            return try finish(.done)
        } catch {
            return (try? finish(.failed("\(error)"))) ?? .failed("\(error)")
        }
    }

    /// The categories for one file: its name and the first part of its text, and the model's reply kept to the set.
    func categorize(_ item: BatchItem) async throws -> [String] {
        let name = (item.path as NSString).lastPathComponent
        let empty = PromptBuilder.categorize(fileName: name, text: "", categories: categories)
        let promptTokens = try await provider.countTokens(Ask.text(of: empty))
        // Enough to tell what a file is; the rest of a long one adds time, not accuracy.
        let budget = min(1500, Summarize.safe(Chunker.budget(contextTokens: provider.contextTokens,
                                                             promptTokens: promptTokens, answerTokens: empty.maxTokens)))
        let first = Chunker(budget: budget).chunks(await text(item.path)).first?.text ?? ""
        let prompt = PromptBuilder.categorize(fileName: name, text: first, categories: categories)
        let reply = try await Summarize.stream(prompt, provider) { _ in }
        try Task.checkCancellation()
        return Categorize.categories(in: reply, from: categories).known
    }

    private func stopIfAsked() async throws -> Status? {
        if let status = stopRequested { return try finish(status) }
        if Task.isCancelled { return try finish(.paused) }
        return nil
    }

    private func finish(_ status: Status) throws -> Status {
        switch status {
        case .done: try store.setJobState(job.id, .done)
        case .cancelled: try store.setJobState(job.id, .cancelled)
        default: try store.setJobState(job.id, .paused)
        }
        report(nil, status)
        return status
    }

    private func report(_ item: String?, _ status: Status) {
        let counts = (try? store.counts(job.id)) ?? BatchCounts()
        onProgress(Progress(counts: counts, current: item, status: status))
    }
}

public enum Categorize {
    /// The reply's comma-separated names: those in the set (matched without case, spelled as in the set), and those
    /// outside it, which are never given.
    public static func categories(in reply: String, from set: [String]) -> (known: [String], unknown: [String]) {
        var known: [String] = [], unknown: [String] = []
        for part in reply.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let name = part.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-*.\"")))
            guard !name.isEmpty else { continue }
            if let match = set.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                if !known.contains(match) { known.append(match) }
            } else {
                unknown.append(name)
            }
        }
        return (known, unknown)
    }
}

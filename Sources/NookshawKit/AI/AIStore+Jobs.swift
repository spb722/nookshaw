import Foundation

/// What a categorize batch covers, as the user chose it: folders, and optionally only some kinds of file.
public struct BatchScope: Codable, Sendable, Equatable {
    public var folders: [String]
    /// Nil: every kind.
    public var kinds: [FileKind]?
    /// Clipboard items too (once clipboard history exists; see `AIActions`).
    public var clipboard: Bool

    public init(folders: [String], kinds: [FileKind]? = nil, clipboard: Bool = false) {
        self.folders = folders
        self.kinds = kinds
        self.clipboard = clipboard
    }

    public var json: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static func from(json: String) -> BatchScope {
        (try? JSONDecoder().decode(BatchScope.self, from: Data(json.utf8))) ?? BatchScope(folders: [])
    }
}

/// One file of a batch, as it was when the batch was planned (or when it was done).
public struct BatchItem: Sendable, Equatable {
    public let path: String
    public let mtime: Double
    public let size: Int64

    public init(path: String, mtime: Double, size: Int64) {
        self.path = path
        self.mtime = mtime
        self.size = size
    }
}

public enum BatchState: String, Sendable {
    case running, paused, cancelled, done

    public var isFinished: Bool { self == .cancelled || self == .done }
}

public enum BatchItemState: String, Sendable {
    case pending, done, failed, skipped
}

public struct BatchJob: Sendable, Equatable {
    public let id: Int64
    public let kind: String
    public let scope: BatchScope
    public let provider: String
    public let state: BatchState
    public let created: Date
}

public struct BatchCounts: Sendable, Equatable {
    public var total = 0, done = 0, failed = 0, skipped = 0

    public init(total: Int = 0, done: Int = 0, failed: Int = 0, skipped: Int = 0) {
        self.total = total
        self.done = done
        self.failed = failed
        self.skipped = skipped
    }

    /// Items handled, however it went.
    public var finished: Int { done + failed + skipped }
    public var pending: Int { total - finished }
}

/// The batches' saved progress: each item's state is written as soon as it's done, so a batch survives a quit or a
/// crash and its Resume goes on with what's left.
extension AIStore {
    public static let categorizeKind = "categorize"

    public func createJob(kind: String = AIStore.categorizeKind, scope: BatchScope, provider: String,
                          items: [BatchItem]) throws -> BatchJob {
        try locked {
            try db.transaction {
                let now = Date().timeIntervalSince1970
                try db.run("INSERT INTO jobs(kind, scope, provider, state, created) VALUES(?, ?, ?, 'running', ?)",
                           [.text(kind), .text(scope.json), .text(provider), .double(now)])
                let id = db.lastInsertID
                for item in items {
                    try db.run("""
                        INSERT OR IGNORE INTO job_items(job, path, mtime, size, state) VALUES(?, ?, ?, ?, 'pending')
                        """, [.int(id), .text(item.path), .double(item.mtime), .int(item.size)])
                }
                return BatchJob(id: id, kind: kind, scope: scope, provider: provider, state: .running,
                                created: Date(timeIntervalSince1970: now))
            }
        }
    }

    public func job(_ id: Int64) throws -> BatchJob? {
        try jobs("WHERE id = ?", [.int(id)]).first
    }

    /// The newest batch of `kind` that's running or paused: what Resume continues (after a quit, "running" means it
    /// was cut off).
    public func unfinishedJob(kind: String = AIStore.categorizeKind) throws -> BatchJob? {
        try jobs("WHERE kind = ? AND state IN ('running', 'paused') ORDER BY id DESC LIMIT 1", [.text(kind)]).first
    }

    private func jobs(_ clause: String, _ values: [SQLValue]) throws -> [BatchJob] {
        try locked {
            var found: [BatchJob] = []
            try db.query("SELECT id, kind, scope, provider, state, created FROM jobs \(clause)", values) { row in
                found.append(BatchJob(id: row.int(0), kind: row.text(1) ?? "",
                                      scope: BatchScope.from(json: row.text(2) ?? "{}"), provider: row.text(3) ?? "",
                                      state: BatchState(rawValue: row.text(4) ?? "") ?? .paused,
                                      created: Date(timeIntervalSince1970: row.double(5))))
            }
            return found
        }
    }

    public func setJobState(_ id: Int64, _ state: BatchState) throws {
        try locked { try db.run("UPDATE jobs SET state = ? WHERE id = ?", [.text(state.rawValue), .int(id)]) }
    }

    /// The items still to do, in the order planned.
    public func pendingItems(_ job: Int64) throws -> [BatchItem] {
        try locked {
            var items: [BatchItem] = []
            try db.query("SELECT path, mtime, size FROM job_items WHERE job = ? AND state = 'pending' ORDER BY rowid",
                         [.int(job)]) { items.append(BatchItem(path: $0.text(0) ?? "", mtime: $0.double(1), size: $0.int(2))) }
            return items
        }
    }

    /// An item finished: its state, and the file as it was when it was done (so a later change is noticed).
    public func setItem(_ job: Int64, _ item: BatchItem, _ state: BatchItemState) throws {
        try locked {
            try db.run("UPDATE job_items SET state = ?, mtime = ?, size = ? WHERE job = ? AND path = ?",
                       [.text(state.rawValue), .double(item.mtime), .int(item.size), .int(job), .text(item.path)])
        }
    }

    public func counts(_ job: Int64) throws -> BatchCounts {
        try locked {
            var counts = BatchCounts()
            try db.query("SELECT state, count(*) FROM job_items WHERE job = ? GROUP BY state", [.int(job)]) { row in
                let n = Int(row.int(1))
                counts.total += n
                switch BatchItemState(rawValue: row.text(0) ?? "") {
                case .done: counts.done += n
                case .failed: counts.failed += n
                case .skipped: counts.skipped += n
                default: break
                }
            }
            return counts
        }
    }

    /// Times from the index (stat) and from Foundation (Date) can differ in the last bits: a change is more than this.
    static let mtimeSlack = 0.01

    static func changed(_ a: BatchItem, _ b: BatchItem) -> Bool {
        abs(a.mtime - b.mtime) > mtimeSlack || a.size != b.size
    }

    /// Before a batch goes on: a file done that has changed since is done again, one that failed is tried again (the
    /// model may have been at fault), and one that's gone is skipped.
    /// `current` gives a file's modification time and size now, or nil when it's gone. Returns how many are redone.
    @discardableResult
    public func redoChanged(_ job: Int64, current: (String) -> BatchItem?) throws -> Int {
        try locked {
            var items: [(BatchItem, String)] = []
            try db.query("SELECT path, mtime, size, state FROM job_items WHERE job = ?", [.int(job)]) {
                items.append((BatchItem(path: $0.text(0) ?? "", mtime: $0.double(1), size: $0.int(2)), $0.text(3) ?? ""))
            }
            var redone = 0
            try db.transaction {
                for (item, state) in items {
                    guard let now = current(item.path) else {
                        if state == BatchItemState.pending.rawValue { try setItem(job, item, .skipped) }
                        continue
                    }
                    if state == BatchItemState.failed.rawValue
                        || state != BatchItemState.pending.rawValue && Self.changed(now, item) {
                        try db.run("UPDATE job_items SET state = 'pending', mtime = ?, size = ? WHERE job = ? AND path = ?",
                                   [.double(now.mtime), .int(now.size), .int(job), .text(item.path)])
                        redone += 1
                    }
                }
            }
            return redone
        }
    }

    /// Of `items`, those an earlier categorize batch already did and that haven't changed since: a new batch leaves
    /// them out, so running it again only does new and changed files.
    public func alreadyCategorized(_ items: [BatchItem]) throws -> Set<String> {
        try locked {
            var done: [String: (Double, Int64)] = [:]
            try db.query("""
                SELECT i.path, i.mtime, i.size FROM job_items i JOIN jobs j ON j.id = i.job
                WHERE j.kind = ? AND i.state = 'done' ORDER BY i.rowid
                """, [.text(Self.categorizeKind)]) { done[$0.text(0) ?? ""] = ($0.double(1), $0.int(2)) }
            return Set(items.filter { item in
                done[item.path].map { !Self.changed(BatchItem(path: item.path, mtime: $0.0, size: $0.1), item) } ?? false
            }.map(\.path))
        }
    }
}

import Foundation

/// What the AI actions keep: the categories, the tags a categorize batch gave, the batches' progress (so one survives a
/// quit) and the rename journal (for Undo). It's `ai.sqlite`, apart from the index, so wiping or rebuilding the index
/// loses no tags and no undo, and the index's schema never changes for AI. Opened only when an AI action needs it.
/// One connection, shared by the app's actions, a running batch and search's tag filter, so every call takes `lock`.
public final class AIStore: @unchecked Sendable {
    public static let file = "ai.sqlite"
    static let schemaVersion: Int64 = 2

    /// Offered on a new store; the user can rename or remove them and add their own.
    public static let defaultCategories = ["Invoice", "Receipt", "Contract", "Meeting notes", "Code", "Screenshot",
                                           "Personal document", "Other"]

    public let db: Database
    public let url: URL
    private let lock = NSRecursiveLock()

    /// `directory`: the app's Application Support folder (tests pass a temporary one).
    public init(directory: URL = AppPaths.applicationSupport) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(Self.file)
        db = try Database(path: url.path)
        try migrate()
    }

    private func migrate() throws {
        var version: Int64 = 0
        try db.query("PRAGMA user_version") { version = $0.int(0) }
        guard version <= Self.schemaVersion else {
            throw Database.Failure(message: "ai.sqlite was made by a newer Nookshaw (schema \(version))")
        }
        guard version < Self.schemaVersion else { return }
        try db.transaction {
            try db.query("PRAGMA user_version") { version = $0.int(0) }
            if version == 0 { try create() }
            if version == 1 {
                // 2: the renamed file's number, so Undo can tell it from another file given the name since.
                try db.execute("ALTER TABLE renames ADD COLUMN file INTEGER; PRAGMA user_version = 2;")
            }
        }
    }

    private func create() throws {
        try db.execute("""
            CREATE TABLE categories(
                name TEXT PRIMARY KEY COLLATE NOCASE,
                position INTEGER NOT NULL,
                builtin INTEGER NOT NULL DEFAULT 0    -- one of the defaults (still removable)
            );
            CREATE TABLE tags(
                path TEXT NOT NULL,
                file_id INTEGER,                      -- the index's files.id when it was tagged, if known
                category TEXT NOT NULL COLLATE NOCASE,
                source TEXT NOT NULL,                 -- 'batch' (and the job) or 'user'
                assigned_at REAL NOT NULL,
                PRIMARY KEY(path, category)
            );
            CREATE INDEX tags_category ON tags(category);
            CREATE TABLE jobs(
                id INTEGER PRIMARY KEY,
                kind TEXT NOT NULL,                   -- 'categorize'
                scope TEXT NOT NULL,                  -- JSON: folders, kinds, clipboard
                provider TEXT NOT NULL,               -- the label it was confirmed with
                state TEXT NOT NULL,                  -- running | paused | cancelled | done
                created REAL NOT NULL
            );
            CREATE TABLE job_items(
                job INTEGER NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
                path TEXT NOT NULL,
                mtime REAL NOT NULL,                  -- as it was when done: a changed file is done again
                size INTEGER NOT NULL,
                state TEXT NOT NULL,                  -- pending | done | failed | skipped
                PRIMARY KEY(job, path)
            );
            CREATE TABLE renames(
                id INTEGER PRIMARY KEY,
                batch INTEGER NOT NULL,               -- one Undo reverses a batch
                folder TEXT NOT NULL,
                old_name TEXT NOT NULL,
                new_name TEXT NOT NULL,
                at REAL NOT NULL,
                undone INTEGER NOT NULL DEFAULT 0,
                file INTEGER                          -- the file's number (inode) under its new name
            );
            CREATE INDEX renames_batch ON renames(batch);
            PRAGMA user_version = \(Self.schemaVersion);
            """)
        for (position, name) in Self.defaultCategories.enumerated() {
            try db.run("INSERT INTO categories(name, position, builtin) VALUES(?, ?, 1)",
                       [.text(name), .int(Int64(position))])
        }
    }

    /// The current set, in the user's order.
    public func categories() throws -> [String] {
        try locked {
            var names: [String] = []
            try db.query("SELECT name FROM categories ORDER BY position, name") { names.append($0.text(0) ?? "") }
            return names
        }
    }

    /// `body` alone on the connection.
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

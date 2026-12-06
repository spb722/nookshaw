import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

extension IndexStore {
    static func duplicatePredicate(_ scope: DuplicateScope) -> (String, [String]) {
        var values: [String] = []
        func ranges(_ folders: [String]) -> String {
            let ranges = folders.flatMap(Self.pathRanges(under:))
            values += ranges.flatMap { [$0.from, $0.to] }
            return ranges.isEmpty ? "0" : ranges.map { _ in "(f.path >= ? AND f.path < ?)" }.joined(separator: " OR ")
        }
        let included = ranges(scope.folders), excluded = ranges(scope.skippedFolders)
        let kinds = scope.kinds.map(\.rawValue).sorted()
        values += kinds
        let kindsSQL = kinds.isEmpty ? "0" : "f.kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))"
        return ("f.size > 0 AND (\(included)) AND NOT (\(excluded)) AND \(kindsSQL)", values)
    }

    /// Read-only query; does not alter the store's scope or its rows.
    public func duplicateFiles(scope: DuplicateScope) throws -> [FileRecord] {
        let (predicate, values) = Self.duplicatePredicate(scope)
        var records: [FileRecord] = []
        try db.query("SELECT \(Self.fileColumns.split(separator: ",").map { "f." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ",")) FROM files f WHERE \(predicate) ORDER BY f.id",
                     values.map(SQLValue.text)) { records.append(Self.record($0)) }
        return records
    }
}

/// Dedicated read-only connection and one WAL snapshot for the entire scan. Never opens or migrates an index.
final class DuplicateIndexSnapshot {
    private let handle: OpaquePointer
    init(file: URL) throws {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard result == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw Database.Failure(message: "Cannot open duplicate index read-only")
        }
        handle = connection
        sqlite3_busy_timeout(handle, 5000)
        do { try query("BEGIN") { _ in } }
        catch { sqlite3_close(handle); throw error }
    }
    deinit { sqlite3_exec(handle, "ROLLBACK", nil, nil, nil); sqlite3_close(handle) }

    struct Row {
        let statement: OpaquePointer
        func int(_ col: Int32) -> Int64 { sqlite3_column_int64(statement, col) }
        func double(_ col: Int32) -> Double { sqlite3_column_double(statement, col) }
        func text(_ col: Int32) -> String { sqlite3_column_text(statement, col).map { String(cString: $0) } ?? "" }
        func blob(_ col: Int32) -> Data? {
            guard let pointer = sqlite3_column_blob(statement, col) else { return nil }
            return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, col)))
        }
    }
    func query(_ sql: String, _ values: [String] = [], row: (Row) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Database.Failure(message: String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        for (i, value) in values.enumerated() {
            let result = sqlite3_bind_text(statement, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard result == SQLITE_OK else { throw Database.Failure(message: "Cannot bind duplicate scope") }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw Database.Failure(message: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    func files(scope: DuplicateScope, visit: (FileRecord, Int, Int64, String) throws -> Void) throws {
        let (predicate, values) = IndexStore.duplicatePredicate(scope)
        try query("""
            SELECT f.id, f.path, f.kind, f.size, f.mtime, f.inode, f.device, f.state,
                   COUNT(s.vec), MIN(CASE WHEN s.vec IS NOT NULL THEN s.id END),
                   MIN(CASE WHEN s.vec IS NOT NULL THEN s.modality END)
            FROM files f LEFT JOIN segments s ON s.file = f.id
            WHERE \(predicate) GROUP BY f.id ORDER BY f.id
            """, values) { row in
            let file = FileRecord(id: row.int(0), path: row.text(1), kind: FileKind(rawValue: row.text(2)) ?? .doc,
                                  size: row.int(3), mtime: row.double(4), inode: UInt64(bitPattern: row.int(5)),
                                  device: UInt64(bitPattern: row.int(6)), state: row.text(7))
            try visit(file, Int(row.int(8)), row.int(9), row.text(10))
        }
    }

    /// Only a tile of fp16 blobs is read at a time, including on indexes larger than 60k vectors.
    func vectors(ids: [Int64]) throws -> [Int64: Data] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int64: Data] = [:]
        try query("SELECT id, vec FROM segments WHERE id IN (\(ids.map(String.init).joined(separator: ",")))") {
            result[$0.int(0)] = $0.blob(1)
        }
        return result
    }
}

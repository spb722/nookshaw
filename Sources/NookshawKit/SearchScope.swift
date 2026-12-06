import Foundation

/// What the search window's Folder and Date filters allow, applied before ranking so a filtered search ranks within
/// what it allows: files inside any of `pathPrefixes` (whole path components, so "/a/b" never takes "/a/bc"), modified
/// in `modified` (seconds since 1970, half-open). Nil parts allow everything.
public struct SearchScope: Sendable, Equatable {
    public var pathPrefixes: [String]?
    public var modified: Range<Double>?

    public init(pathPrefixes: [String]? = nil, modified: Range<Double>? = nil) {
        self.pathPrefixes = pathPrefixes
        self.modified = modified
    }

    public var isEmpty: Bool { pathPrefixes == nil && modified == nil }
}

extension Searcher {
    /// The files `scope` allows, or nil when it allows everything.
    func scopedFiles(_ scope: SearchScope?) throws -> Set<Int64>? {
        guard let scope, !scope.isEmpty else { return nil }
        var files = Set<Int64>()
        let ranges = scope.pathPrefixes.map { prefixes in
            prefixes.flatMap { IndexStore.pathRanges(under: $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0) }
        }
        let modified = scope.modified ?? -Double.greatestFiniteMagnitude..<Double.greatestFiniteMagnitude
        for range in ranges ?? [("", "\u{10FFFF}")] {
            try store.db.query("SELECT id FROM files WHERE path >= ? AND path < ? AND mtime >= ? AND mtime < ?",
                               [.text(range.0), .text(range.1), .double(modified.lowerBound),
                                .double(modified.upperBound)]) { files.insert($0.int(0)) }
        }
        return files
    }

    /// How many of each category's files are in the index under `roots`, and allowed by `scope` and `kinds`: the counts
    /// the category pills and Settings show. Tag rows for files the index no longer has (deleted, moved away, outside
    /// the folders) don't count, so a count always matches what searching the category lists.
    public func liveTagCounts(_ tagged: [String: Set<String>], roots: [String], scope: SearchScope? = nil,
                              kinds: Set<FileKind>? = nil) throws -> [String: Int] {
        let inRoots = try scopedFiles(SearchScope(pathPrefixes: roots))
        let allowed = try scopedFiles(scope)
        var counts: [String: Int] = [:]
        for (category, paths) in tagged {
            let list = Array(paths)
            var count = 0
            for start in stride(from: 0, to: list.count, by: 500) {
                let slice = list[start..<min(start + 500, list.count)]
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                try store.db.query("SELECT id, kind FROM files WHERE path IN (\(marks))", slice.map { .text($0) }) { row in
                    let id = row.int(0)
                    guard inRoots?.contains(id) != false, allowed?.contains(id) != false else { return }
                    if let kinds, !kinds.contains(FileKind(rawValue: row.text(1) ?? "") ?? .doc) { return }
                    count += 1
                }
            }
            counts[category] = count
        }
        return counts
    }
}

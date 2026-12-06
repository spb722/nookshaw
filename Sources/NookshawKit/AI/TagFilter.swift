import Foundation

/// The `tag:` tokens of a search: `tag:invoice`, `tag:meeting-notes`, `tag:"Meeting notes"`. They filter by the
/// categories a categorize batch gave (`AIStore`), alone or with words: "tag:invoice stripe".
public enum TagQuery {
    /// The query without its tag tokens (spaces tidied), and the tags as typed (quotes gone, `-`/`_` as spaces).
    public static func split(_ query: String) -> (text: String, tags: [String]) {
        var tags: [String] = []
        var kept = ""
        for token in tokens(query) {
            if let tag = tag(in: token) {
                if !tag.isEmpty, !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                    tags.append(tag)
                }
            } else {
                kept += kept.isEmpty ? token : " " + token
            }
        }
        return (kept, tags)
    }

    /// `query` without the token(s) for `tag` (the filter chip's ×).
    public static func removing(_ tag: String, from query: String) -> String {
        tokens(query).filter { token in
            self.tag(in: token).map { $0.caseInsensitiveCompare(tag) != .orderedSame } ?? true
        }.joined(separator: " ")
    }

    /// `query` with a token for `tag` added (a tag picked from a result's menu).
    public static func adding(_ tag: String, to query: String) -> String {
        guard !split(query).tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { return query }
        let token = tag.contains(" ") ? "tag:\"\(tag)\"" : "tag:\(tag)"
        let rest = query.trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? token : "\(token) \(rest)"
    }

    /// Whether a typed tag means `category`: case aside, with `-` and `_` for spaces.
    public static func matches(_ typed: String, _ category: String) -> Bool {
        loose(typed) == loose(category)
    }

    static func loose(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").joined(separator: " ")
    }

    private static func tag(in token: String) -> String? {
        guard token.lowercased().hasPrefix("tag:") else { return nil }
        let value = token.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        return value.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").joined(separator: " ")
    }

    /// Words split at spaces, a quoted `tag:"…"` kept whole.
    private static func tokens(_ query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for character in query {
            if character == "\"" || character == "“" || character == "”" {
                quoted.toggle()
                current.append(character)
            } else if character.isWhitespace, !quoted {
                if !current.isEmpty { tokens.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

/// Search's tag filter. The app sets `lookup` while AI is on (to its `AIStore`); with it unset, a `tag:` token is an
/// ordinary word, exactly as before AI existed.
public enum TagFilter {
    /// The paths that have all the typed tags (resolved to categories by the app), or an empty set when one is no
    /// category.
    public typealias Lookup = @Sendable (_ typed: [String]) -> Set<String>

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: Lookup?

    public static var lookup: Lookup? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

extension Searcher {
    /// The query without its tag tokens, and the files the tags allow (nil: no tag filter, AI off or no tags).
    func tagFilter(_ text: String) throws -> (text: String, files: Set<Int64>?) {
        guard let lookup = TagFilter.lookup else { return (text, nil) }
        let (rest, tags) = TagQuery.split(text)
        guard !tags.isEmpty else { return (text, nil) }
        let paths = Array(lookup(tags))
        var files = Set<Int64>()
        // In slices: SQLite takes at most 32,766 bound values at once.
        for start in stride(from: 0, to: paths.count, by: 500) {
            let slice = paths[start..<min(start + 500, paths.count)]
            let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
            try store.db.query("SELECT id FROM files WHERE path IN (\(marks))", slice.map { .text($0) }) {
                files.insert($0.int(0))
            }
        }
        return (rest, files)
    }

    /// A tag alone ("tag:invoice"): every file with it, newest first, pointing at the file itself. `limit` nil: all.
    func taggedFiles(_ files: Set<Int64>, kinds: Set<FileKind>?, limit: Int?) throws -> [SearchHit] {
        let limit = limit ?? Int.max
        var hits: [SearchHit] = []
        // A query a slice, not one a file: this runs on every keystroke. Each file has one 'name' segment.
        let ids = Array(files)
        for start in stride(from: 0, to: ids.count, by: 500) {
            let slice = ids[start..<min(start + 500, ids.count)]
            let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
            try store.db.query("""
                SELECT f.path, f.kind, f.mtime, f.size, f.info, min(s.id) FROM files f
                JOIN segments s ON s.file = f.id AND s.kind = 'name' WHERE f.id IN (\(marks)) GROUP BY f.id
                """, slice.map { .int($0) }) { row in
                let kind = FileKind(rawValue: row.text(1) ?? "") ?? .doc
                guard kinds?.contains(kind) ?? true else { return }
                var info: [String: String] = [:]
                if let json = row.text(4)?.data(using: .utf8) {
                    info = (try? JSONSerialization.jsonObject(with: json) as? [String: String]) ?? [:]
                }
                hits.append(SearchHit(path: row.text(0) ?? "", kind: kind, score: 1, z: nil, cosine: nil,
                                      keywordRank: nil, segment: .name, segmentID: row.int(5), loc: nil, locEnd: nil,
                                      excerpt: nil, modified: row.double(2), size: row.int(3), info: info))
            }
        }
        return Array(hits.sorted { $0.modified > $1.modified || ($0.modified == $1.modified && $0.path < $1.path) }
            .prefix(limit))
    }
}

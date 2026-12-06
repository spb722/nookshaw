import Foundation

/// Categories (the set a batch may pick from, which the user edits) and tags (what a batch gave, which the user can
/// take off an item). Tags are keyed by path; a rename moves them along (`Renamer`).
extension AIStore {
    public enum CategoryProblem: Error, Equatable, CustomStringConvertible {
        /// A batch's reply lists categories with commas, one line: a name with a comma or a line break could never
        /// be matched.
        case empty, exists(String), missing(String), comma

        public var description: String {
            switch self {
            case .empty: "A category needs a name"
            case .exists(let name): "There's already a category called \(name)"
            case .missing(let name): "There's no category called \(name)"
            case .comma: "A category name can't have a comma or a line break"
            }
        }
    }

    // MARK: Categories

    public func addCategory(_ name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CategoryProblem.empty }
        guard !Self.hasSeparator(name) else { throw CategoryProblem.comma }
        try locked {
            if let existing = try category(named: name) { throw CategoryProblem.exists(existing) }
            var last: Int64 = -1
            try db.query("SELECT coalesce(max(position), -1) FROM categories") { last = $0.int(0) }
            try db.run("INSERT INTO categories(name, position, builtin) VALUES(?, ?, 0)", [.text(name), .int(last + 1)])
        }
    }

    /// Renames a category, and the tags that use it, so a renamed category keeps its items.
    public func renameCategory(_ old: String, to new: String) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { throw CategoryProblem.empty }
        guard !Self.hasSeparator(new) else { throw CategoryProblem.comma }
        try locked {
            guard let current = try category(named: old) else { throw CategoryProblem.missing(old) }
            if let other = try category(named: new), other.caseInsensitiveCompare(current) != .orderedSame {
                throw CategoryProblem.exists(other)
            }
            try db.transaction {
                try db.run("UPDATE categories SET name = ? WHERE name = ?", [.text(new), .text(current)])
                try db.run("UPDATE tags SET category = ? WHERE category = ?", [.text(new), .text(current)])
            }
        }
    }

    static func hasSeparator(_ name: String) -> Bool {
        name.contains { $0 == "," || $0.isNewline }
    }

    /// Removes a category and its tags: a filter for a category that's gone would find nothing it could still give.
    public func removeCategory(_ name: String) throws {
        try locked {
            try db.transaction {
                try db.run("DELETE FROM categories WHERE name = ?", [.text(name)])
                try db.run("DELETE FROM tags WHERE category = ?", [.text(name)])
            }
        }
    }

    /// The category as it's spelled in the set, matched without case.
    public func category(named name: String) throws -> String? {
        try locked {
            var found: String?
            try db.query("SELECT name FROM categories WHERE name = ?", [.text(name.trimmingCharacters(in: .whitespaces))]) {
                found = $0.text(0)
            }
            return found
        }
    }

    // MARK: Tags

    /// What a batch decided for `path`: its earlier batch tags are replaced; tags the user set stay.
    public func setBatchTags(_ categories: [String], for path: String, fileID: Int64? = nil) throws {
        try locked {
            try db.transaction {
                try db.run("DELETE FROM tags WHERE path = ? AND source = 'batch'", [.text(path)])
                let now = Date().timeIntervalSince1970
                for category in categories {
                    try db.run("""
                        INSERT OR IGNORE INTO tags(path, file_id, category, source, assigned_at) VALUES(?, ?, ?, 'batch', ?)
                        """, [.text(path), fileID.map { .int($0) } ?? .null, .text(category), .double(now)])
                }
            }
        }
    }

    public func addTag(_ category: String, to path: String) throws {
        try locked {
            guard let name = try self.category(named: category) else { throw CategoryProblem.missing(category) }
            try db.run("""
                INSERT OR IGNORE INTO tags(path, category, source, assigned_at) VALUES(?, ?, 'user', ?)
                """, [.text(path), .text(name), .double(Date().timeIntervalSince1970)])
        }
    }

    public func removeTag(_ category: String, from path: String) throws {
        try locked { try db.run("DELETE FROM tags WHERE path = ? AND category = ?", [.text(path), .text(category)]) }
    }

    /// The item's tags, in the categories' order.
    public func tags(of path: String) throws -> [String] {
        try locked {
            var names: [String] = []
            try db.query("""
                SELECT t.category FROM tags t LEFT JOIN categories c ON c.name = t.category
                WHERE t.path = ? ORDER BY coalesce(c.position, 1e9), t.category
                """, [.text(path)]) { names.append($0.text(0) ?? "") }
            return names
        }
    }

    /// The paths that have every one of `categories` (a search's tag filter).
    public func paths(taggedWith categories: [String]) throws -> Set<String> {
        guard !categories.isEmpty else { return [] }
        return try locked {
            var paths = Set<String>()
            let marks = Array(repeating: "?", count: categories.count).joined(separator: ",")
            try db.query("""
                SELECT path FROM tags WHERE category IN (\(marks)) GROUP BY path HAVING count(DISTINCT category) = ?
                """, categories.map { .text($0) } + [.int(Int64(Set(categories.map { $0.lowercased() }).count))]) {
                paths.insert($0.text(0) ?? "")
            }
            return paths
        }
    }

    /// How many items each category has (Settings' category list).
    public func tagCounts() throws -> [String: Int] {
        try locked {
            var counts: [String: Int] = [:]
            try db.query("SELECT category, count(*) FROM tags GROUP BY category") {
                counts[$0.text(0) ?? ""] = Int($0.int(1))
            }
            return counts
        }
    }

    /// A file got a new name: its tags go with it.
    public func moveTags(from old: String, to new: String) throws {
        try locked { try db.run("UPDATE OR REPLACE tags SET path = ? WHERE path = ?", [.text(new), .text(old)]) }
    }
}

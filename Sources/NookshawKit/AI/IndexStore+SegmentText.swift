import Foundation

/// A segment's text as it's written, with its file and place: what the AI actions read (Ask's passages, a file to sum
/// up or check).
public struct SegmentText: Sendable, Equatable {
    public let id: Int64
    public let file: Int64
    public let path: String
    public let kind: SegmentKind
    public let loc: Double?
    public let locEnd: Double?
    public let text: String

    /// As the chunker takes it.
    public var piece: TextPiece { TextPiece(text, loc: loc, locEnd: locEnd) }
}

/// Read-only: the AI actions never change the index.
extension IndexStore {
    private static let segmentTextSQL = """
        SELECT s.id, s.file, f.path, s.kind, s.loc, s.loc_end, coalesce(fts.original, fts.body)
        FROM segments s JOIN files f ON f.id = s.file JOIN fts ON fts.rowid = s.id
        """

    /// One segment's text (a search hit's `segmentID`), or nil when it has none: a picture, a file name.
    public func segmentText(id: Int64) throws -> SegmentText? {
        var found: SegmentText?
        try db.query(Self.segmentTextSQL + " WHERE s.id = ? AND s.kind != 'name'", [.int(id)]) { found = Self.segment($0) }
        return found
    }

    /// Several segments' texts, in the order asked (missing ones left out).
    public func segmentTexts(ids: [Int64]) throws -> [SegmentText] {
        try ids.compactMap { try segmentText(id: $0) }
    }

    /// Every piece of text of the file at `path`, in reading order (pages, passages, lines, moments), its name left out.
    public func segmentTexts(ofFile path: String) throws -> [SegmentText] {
        var found: [SegmentText] = []
        try db.query(Self.segmentTextSQL + " WHERE f.path = ? AND s.kind != 'name' ORDER BY coalesce(s.loc, 0), s.id",
                     [.text(path)]) { found.append(Self.segment($0)) }
        return found.filter { !$0.text.isEmpty }
    }

    private static func segment(_ row: Statement) -> SegmentText {
        SegmentText(id: row.int(0), file: row.int(1), path: row.text(2) ?? "",
                    kind: SegmentKind(rawValue: row.text(3) ?? "") ?? .chunk,
                    loc: row.isNull(4) ? nil : row.double(4), locEnd: row.isNull(5) ? nil : row.double(5),
                    text: row.text(6) ?? "")
    }
}

/// What a categorize batch may cover: the indexed files under the chosen folders (of the chosen kinds), as they were
/// indexed. Read-only, like the rest.
extension IndexStore {
    public struct IndexedFile: Sendable, Equatable {
        public let path: String
        public let kind: FileKind
        public let mtime: Double
        public let size: Int64

        public var item: BatchItem { BatchItem(path: path, mtime: mtime, size: size) }
    }

    /// Files indexed (done or partly read) under `folders`, of `kinds` (nil: any), in path order.
    public func indexedFiles(under folders: [String], kinds: Set<FileKind>? = nil) throws -> [IndexedFile] {
        var found: [IndexedFile] = []
        for folder in folders {
            let prefix = folder.hasSuffix("/") ? folder : folder + "/"
            // Paths under the folder: [prefix, prefix + U+10FFFF), so LIKE's wildcards in a name can't match more.
            try db.query("""
                SELECT path, kind, mtime, size FROM files WHERE state IN ('done', 'partial') AND path >= ? AND path < ?
                ORDER BY path
                """, [.text(prefix), .text(prefix + "\u{10FFFF}")]) { row in
                let kind = FileKind(rawValue: row.text(1) ?? "") ?? .doc
                guard kinds?.contains(kind) ?? true else { return }
                found.append(IndexedFile(path: row.text(0) ?? "", kind: kind, mtime: row.double(2), size: row.int(3)))
            }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.path).inserted }
    }
}

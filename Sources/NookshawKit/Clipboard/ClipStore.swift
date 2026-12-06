import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// One connection, confined to one serial queue, like Database. Each process may open its own connection.
/// All paths are supplied by the caller; tests and debug launches never fall back to the user's support folder.
public final class ClipStore {
    public enum Failure: Error {
        case invalidFiles, invalidImage, unsafeImageDirectory, invalidVector, awaitingOCR, textTooLarge
    }

    public let directory: URL
    public let file: URL
    public let limits: ClipLimits
    let db: Database
    private let clock: () -> Date
    private let logger: (String) -> Void
    private let images: URL

    public init(directory: URL, limits: ClipLimits = ClipLimits(), clock: @escaping () -> Date = Date.init,
                logger: @escaping (String) -> Void = { _ in }) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        file = self.directory.appendingPathComponent("clips.sqlite")
        images = self.directory.appendingPathComponent("images")
        self.limits = limits
        self.clock = clock
        self.logger = logger
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        guard images.resolvingSymlinksInPath().path == images.path else { throw Failure.unsafeImageDirectory }
        db = try Database(path: file.path)
        try db.transaction {
            var version: Int64 = 0
            try db.query("PRAGMA user_version") { version = $0.int(0) }
            guard version <= 1 else { throw Database.Failure(message: "clipboard database is newer than this app") }
            guard version == 0 else { return }
            try db.execute("""
                CREATE TABLE clips(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL, hash TEXT NOT NULL UNIQUE,
                    text TEXT, url TEXT, files TEXT NOT NULL DEFAULT '[]',
                    image_path TEXT, thumb_path TEXT, bytes INTEGER NOT NULL,
                    source_bundle TEXT, source_name TEXT,
                    first_copied REAL NOT NULL, last_copied REAL NOT NULL,
                    copy_count INTEGER NOT NULL DEFAULT 1, pinned INTEGER NOT NULL DEFAULT 0,
                    ocr_state TEXT NOT NULL, embed_state TEXT NOT NULL, ocr_text TEXT
                );
                CREATE INDEX clips_recency ON clips(pinned, last_copied);
                CREATE INDEX clips_ocr ON clips(ocr_state, first_copied);
                CREATE INDEX clips_embed ON clips(embed_state, first_copied);
                CREATE VIRTUAL TABLE clips_fts USING fts5(text, url, file_names, source_name, ocr_text,
                    tokenize = "unicode61 remove_diacritics 2 categories 'L* N* Co M*'");
                CREATE TABLE clip_vectors(
                    clip_id INTEGER PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE,
                    vec BLOB NOT NULL CHECK(length(vec) = 1536)
                );
                CREATE TRIGGER clips_delete_fts AFTER DELETE ON clips BEGIN
                    DELETE FROM clips_fts WHERE rowid = old.id;
                END;
                PRAGMA user_version = 1;
                """)
        }
    }

    /// Nil means a size limit rejected the copy, or the budget evicted it. Log messages contain no clip contents.
    @discardableResult
    public func insert(text: String, sourceBundleID: String? = nil, sourceName: String? = nil) throws -> ClipRecord? {
        guard text.utf8.count <= limits.textBytes else { logger("clipboard: skipped (text size)"); return nil }
        return try save(kind: .text, payload: Data(text.utf8), text: text,
                        sourceBundleID: sourceBundleID, sourceName: sourceName)
    }

    @discardableResult
    public func insert(url: URL, sourceBundleID: String? = nil, sourceName: String? = nil) throws -> ClipRecord? {
        let string = url.absoluteString
        guard string.utf8.count <= limits.textBytes else { logger("clipboard: skipped (text size)"); return nil }
        return try save(kind: .link, payload: Data(string.utf8), url: string,
                        sourceBundleID: sourceBundleID, sourceName: sourceName)
    }

    @discardableResult
    public func insert(files: [URL], sourceBundleID: String? = nil, sourceName: String? = nil) throws -> ClipRecord? {
        guard !files.isEmpty, files.allSatisfy(\.isFileURL) else { throw Failure.invalidFiles }
        // JSON frames each path, including paths that themselves contain newlines or separators.
        let paths = files.map(\.path)
        let payload = try JSONEncoder().encode(paths.sorted())
        guard payload.count <= limits.textBytes else { logger("clipboard: skipped (file list size)"); return nil }
        return try save(kind: .files, payload: payload, paths: paths,
                        sourceBundleID: sourceBundleID, sourceName: sourceName)
    }

    @discardableResult
    public func insert(image: ClipImage, sourceBundleID: String? = nil, sourceName: String? = nil,
                       ocrEnabled: Bool = true) throws -> ClipRecord? {
        guard image.width > 0, image.height > 0, image.sourceByteCount >= 0, !image.pngData.isEmpty else {
            throw Failure.invalidImage
        }
        let (pixels, overflow) = Int64(image.width).multipliedReportingOverflow(by: Int64(image.height))
        guard !overflow, pixels <= limits.imagePixels, image.sourceByteCount <= limits.imageBytes,
              image.pngData.count <= limits.imageBytes, (image.thumbnailData?.count ?? 0) <= limits.imageBytes else {
            logger("clipboard: skipped (image size)")
            return nil
        }
        return try save(kind: .image, payload: image.pngData, image: image,
                        sourceBundleID: sourceBundleID, sourceName: sourceName,
                        ocrPending: ocrEnabled && pixels <= limits.ocrPixels)
    }

    public func item(id: Int64) throws -> ClipRecord? {
        try records("SELECT \(Self.columns) FROM clips WHERE id = ?", [.int(id)]).first
    }

    public func list(limit: Int = 200, offset: Int = 0) throws -> [ClipRecord] {
        try records("SELECT \(Self.columns) FROM clips ORDER BY last_copied DESC, id DESC LIMIT ? OFFSET ?",
                    [.int(Int64(max(0, limit))), .int(Int64(max(0, offset)))])
    }

    public func count() throws -> Int {
        var count = 0
        try db.query("SELECT count(*) FROM clips") { count = Int($0.int(0)) }
        return count
    }

    public func pin(id: Int64, pinned: Bool = true) throws {
        try db.run("UPDATE clips SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .int(id)])
    }

    /// Copy-back uses this instead of re-encoding a stored image. The item keeps the app it was copied from: Nookshaw
    /// putting it back isn't a new source, and the source name stays searchable.
    public func bump(id: Int64) throws {
        try db.transaction {
            try bumpRow(id: id, date: clock(), source: nil)
            try index(id: id)
        }
    }

    @discardableResult
    public func delete(id: Int64) throws -> Bool {
        try remove(where: "id = ?", values: [.int(id)]) > 0
    }

    @discardableResult
    public func clearHistory(includePinned: Bool = false) throws -> Int {
        try remove(where: includePinned ? "1" : "pinned = 0")
    }

    @discardableResult
    public func cleanup(retention: ClipRetention = .default) throws -> Int {
        var removed = 0
        if retention != .forever {
            let cutoff = clock().addingTimeInterval(-Double(retention.rawValue) * 86_400)
            removed = try remove(where: "pinned = 0 AND last_copied < ?", values: [.double(cutoff.timeIntervalSince1970)])
        }
        return try removed + enforceBudget()
    }

    /// Stored payload bytes, including thumbnails, OCR and float16 vectors; referenced files cost only their paths.
    public func storedBytes() throws -> Int64 {
        var bytes: Int64 = 0
        try db.query("""
            SELECT coalesce(sum(bytes + coalesce(length(CAST(ocr_text AS BLOB)), 0)), 0)
                + (SELECT coalesce(sum(length(vec)), 0) FROM clip_vectors) FROM clips
            """) { bytes = $0.int(0) }
        return bytes
    }

    @discardableResult
    public func enforceBudget() throws -> Int {
        var ids: [Int64] = []
        try db.transaction {
            var excess = try storedBytes() - limits.storageBytes
            guard excess > 0 else { return }
            // The indexed order starts with the oldest unpinned copy. Pinned rows are never budget victims.
            try db.query("""
                SELECT id, bytes + coalesce(length(CAST(ocr_text AS BLOB)), 0)
                    + coalesce((SELECT length(vec) FROM clip_vectors WHERE clip_id = clips.id), 0)
                FROM clips WHERE pinned = 0 ORDER BY last_copied, id
                """) { row in
                if excess > 0 { ids.append(row.int(0)); excess -= row.int(1) }
            }
            for id in ids { try db.run("DELETE FROM clips WHERE id = ?", [.int(id)]) }
        }
        for id in ids { try removeImageFolder(id: id) }
        return ids.count
    }

    // These queries deliberately do not claim work: the app has one serial batch scheduler. Missing ids in
    // setOCRText/setVector are no-ops, so a result arriving after the user cleared history cannot resurrect it.
    public func pendingOCR(limit: Int = 32) throws -> [ClipRecord] {
        try records("""
            SELECT \(Self.columns) FROM clips WHERE ocr_state = 'pending'
            ORDER BY first_copied, id LIMIT ?
            """, [.int(Int64(max(0, limit)))])
    }

    public func pendingEmbedding(limit: Int = 32) throws -> [ClipRecord] {
        try records("""
            SELECT \(Self.columns) FROM clips WHERE embed_state = 'pending' AND ocr_state != 'pending'
            ORDER BY first_copied, id LIMIT ?
            """, [.int(Int64(max(0, limit)))])
    }

    public func pendingWorkCount() throws -> Int {
        var count = 0
        try db.query("SELECT count(*) FROM clips WHERE ocr_state = 'pending' OR embed_state = 'pending'") {
            count = Int($0.int(0))
        }
        return count
    }

    public func oldestPendingDate() throws -> Date? {
        var date: Date?
        try db.query("SELECT min(first_copied) FROM clips WHERE ocr_state = 'pending' OR embed_state = 'pending'") {
            if !$0.isNull(0) { date = Date(timeIntervalSince1970: $0.double(0)) }
        }
        return date
    }

    public func setOCRText(id: Int64, text: String) throws {
        guard text.utf8.count <= limits.textBytes else { throw Failure.textTooLarge }
        try db.transaction {
            guard let clip = try item(id: id), clip.kind == .image else { return }
            try db.run("DELETE FROM clip_vectors WHERE clip_id = ?", [.int(id)])
            try db.run("UPDATE clips SET ocr_text = CAST(? AS TEXT), ocr_state = 'done', embed_state = ? WHERE id = ?",
                       [.blob(Data(text.utf8)), .text(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                   ? "skipped" : "pending"), .int(id)])
            try index(id: id)
        }
        try enforceBudget()
    }

    public func skipOCR(id: Int64) throws {
        try db.run("""
            UPDATE clips SET ocr_state = 'skipped', embed_state = 'skipped'
            WHERE id = ? AND ocr_state = 'pending'
            """, [.int(id)])
    }

    public func setVector(id: Int64, vector: [Float]) throws {
        let normalized = try Self.normalized(vector)
        try db.transaction {
            guard let clip = try item(id: id) else { return }
            guard clip.ocrState != .pending else { throw Failure.awaitingOCR }
            try db.run("INSERT OR REPLACE INTO clip_vectors(clip_id, vec) VALUES(?, ?)",
                       [.int(id), .blob(Vectors.half(normalized))])
            try db.run("UPDATE clips SET embed_state = 'done' WHERE id = ?", [.int(id)])
        }
        try enforceBudget()
    }

    public func keywordSearch(_ query: String, limit: Int = 100) throws -> [ClipRecord] {
        let words = query.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard !words.isEmpty else { return try list(limit: limit) }
        guard limit > 0 else { return [] }
        var ids: [Int64] = []
        if query.trimmingCharacters(in: .whitespacesAndNewlines).count <= 2 {
            let pattern = "%" + query.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_") + "%"
            try db.query("""
                SELECT rowid FROM clips_fts WHERE text LIKE ? ESCAPE '\\' OR url LIKE ? ESCAPE '\\'
                    OR file_names LIKE ? ESCAPE '\\' OR source_name LIKE ? ESCAPE '\\' OR ocr_text LIKE ? ESCAPE '\\'
                ORDER BY (SELECT last_copied FROM clips WHERE id = clips_fts.rowid) DESC, rowid DESC LIMIT ?
                """, Array(repeating: .text(pattern), count: 5) + [.int(Int64(limit))]) { ids.append($0.int(0)) }
        } else {
            // Quote every term: pasted FTS syntax is searched as text, never executed as a query operator.
            let match = words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
                .joined(separator: " AND ")
            try db.query("SELECT rowid FROM clips_fts WHERE clips_fts MATCH ? ORDER BY rank, rowid DESC LIMIT ?",
                         [.text(match), .int(Int64(limit))]) { ids.append($0.int(0)) }
        }
        return try ids.compactMap { try item(id: $0) }
    }

    public func cosineSearch(vector: [Float], limit: Int = 100) throws -> [ClipSearchResult] {
        let query = try Self.normalized(vector)
        guard limit > 0 else { return [] }
        var scores: [(id: Int64, score: Float)] = []
        try db.query("SELECT clip_id, vec FROM clip_vectors") { row in
            guard let data = row.blob(1), data.count == Vectors.dimension * 2 else { return }
            var dot: Float = 0, norm: Float = 0
            data.withUnsafeBytes { bytes in
                for i in 0..<Vectors.dimension {
                    let value = Float(Float16(bitPattern: bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
                    dot += value * query[i]
                    norm += value * value
                }
            }
            if norm > 0, norm.isFinite { scores.append((row.int(0), max(-1, min(1, dot / norm.squareRoot())))) }
        }
        scores.sort { $0.score == $1.score ? $0.id > $1.id : $0.score > $1.score }
        return try scores.prefix(limit).compactMap { result in
            try item(id: result.id).map { ClipSearchResult(clip: $0, score: result.score) }
        }
    }

    private func save(kind: ClipKind, payload: Data, text: String? = nil, url: String? = nil,
                      paths: [String] = [], image: ClipImage? = nil, sourceBundleID: String?, sourceName: String?,
                      ocrPending: Bool = false) throws -> ClipRecord? {
        var hasher = SHA256()
        hasher.update(data: Data((kind.rawValue + "\0").utf8))
        hasher.update(data: payload)
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let now = clock()
        let id: Int64 = try db.transaction {
            var existing: Int64?
            try db.query("SELECT id FROM clips WHERE hash = ?", [.text(hash)]) { existing = $0.int(0) }
            if let existing {
                try bumpRow(id: existing, date: now, source: (sourceBundleID, sourceName))
                try index(id: existing)
                return existing
            }
            let files = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
            let bytes = payload.count + (image?.thumbnailData?.count ?? 0)
            try db.run("""
                INSERT INTO clips(kind, hash, text, url, files, bytes, source_bundle, source_name,
                                  first_copied, last_copied, ocr_state, embed_state)
                VALUES(?, ?, CAST(? AS TEXT), ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(kind.rawValue), .text(hash), text.map { .blob(Data($0.utf8)) } ?? .null,
                      .optional(url), .text(files), .int(Int64(bytes)), .optional(sourceBundleID), .optional(sourceName),
                      .double(now.timeIntervalSince1970), .double(now.timeIntervalSince1970),
                      .text(ocrPending ? "pending" : "skipped"),
                      .text(kind == .image && !ocrPending ? "skipped" : "pending")])
            let id = db.lastInsertID
            do {
                if let image {
                    let folder = try imageFolder(id: id)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = .current   // the name Finder and the row show: the user's own clock
                    formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                    let path = folder.appendingPathComponent("Clipboard Image \(formatter.string(from: now)).png")
                    try image.pngData.write(to: path, options: .atomic)
                    var thumb: String?
                    if let thumbnail = image.thumbnailData {
                        let file = folder.appendingPathComponent("thumb.png")
                        try thumbnail.write(to: file, options: .atomic)
                        thumb = file.path
                    }
                    try db.run("UPDATE clips SET image_path = ?, thumb_path = ? WHERE id = ?",
                               [.text(path.path), .optional(thumb), .int(id)])
                }
                try index(id: id)
                return id
            } catch {
                // Remove new assets while the write transaction still owns this id, before it rolls back.
                try? removeImageFolder(id: id)
                throw error
            }
        }
        try enforceBudget()
        return try item(id: id)
    }

    /// `source` nil keeps the item's source app.
    private func bumpRow(id: Int64, date: Date, source: (bundleID: String?, name: String?)?) throws {
        guard let source else {
            try db.run("UPDATE clips SET last_copied = ?, copy_count = copy_count + 1 WHERE id = ?",
                       [.double(date.timeIntervalSince1970), .int(id)])
            return
        }
        try db.run("""
            UPDATE clips SET last_copied = ?, copy_count = copy_count + 1, source_bundle = ?, source_name = ?
            WHERE id = ?
            """, [.double(date.timeIntervalSince1970), .optional(source.bundleID), .optional(source.name), .int(id)])
    }

    private func index(id: Int64) throws {
        try db.run("DELETE FROM clips_fts WHERE rowid = ?", [.int(id)])
        guard let clip = try item(id: id) else { return }
        let fields = [clip.text ?? "", clip.url?.absoluteString ?? "",
                      clip.files.map(\.lastPathComponent).joined(separator: "\n"), clip.sourceName ?? "", clip.ocrText ?? ""]
        try db.run("""
            INSERT INTO clips_fts(rowid, text, url, file_names, source_name, ocr_text)
            VALUES(?, CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT))
            """, [.int(id)] + fields.map { .blob(Data($0.utf8)) })
    }

    private func remove(where condition: String, values: [SQLValue] = []) throws -> Int {
        var ids: [Int64] = []
        try db.transaction {
            try db.query("DELETE FROM clips WHERE \(condition) RETURNING id", values) { ids.append($0.int(0)) }
        }
        for id in ids { try removeImageFolder(id: id) }
        return ids.count
    }

    private func imageFolder(id: Int64) throws -> URL {
        guard images.resolvingSymlinksInPath().path == images.path else { throw Failure.unsafeImageDirectory }
        let folder = images.appendingPathComponent(String(id))
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw Failure.unsafeImageDirectory }
        return folder
    }

    private func removeImageFolder(id: Int64) throws {
        // Never derive a removal target from file references or a stored image_path. Only our generated id folder
        // is owned, and symlink checks stop an altered image directory from reaching outside the store.
        let folder = try imageFolder(id: id)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private static func normalized(_ vector: [Float]) throws -> [Float] {
        guard vector.count == Vectors.dimension, vector.allSatisfy(\.isFinite) else { throw Failure.invalidVector }
        let norm = vector.reduce(0.0) { $0 + Double($1) * Double($1) }.squareRoot()
        guard norm > 0, norm.isFinite else { throw Failure.invalidVector }
        return vector.map { Float(Double($0) / norm) }
    }

    private static let columns = """
        id, kind, hash, text, url, files, image_path, thumb_path, bytes, source_bundle, source_name,
        first_copied, last_copied, copy_count, pinned, ocr_state, embed_state, ocr_text
        """

    private func records(_ sql: String, _ values: [SQLValue] = []) throws -> [ClipRecord] {
        var records: [ClipRecord] = []
        try db.query(sql, values) { row in
            func string(_ column: Int32) -> String? {
                guard !row.isNull(column) else { return nil }
                return row.blob(column).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            guard let kind = ClipKind(rawValue: string(1) ?? ""),
                  let ocr = ClipWorkState(rawValue: string(15) ?? ""),
                  let embed = ClipWorkState(rawValue: string(16) ?? "") else {
                throw Database.Failure(message: "invalid clipboard record")
            }
            let paths = try JSONDecoder().decode([String].self, from: Data((string(5) ?? "[]").utf8))
            records.append(ClipRecord(id: row.int(0), kind: kind, hash: string(2) ?? "", text: string(3),
                                      url: string(4).flatMap(URL.init(string:)), files: paths.map { URL(fileURLWithPath: $0) },
                                      imagePath: string(6), thumbnailPath: string(7), bytes: row.int(8),
                                      sourceBundleID: string(9), sourceName: string(10),
                                      firstCopied: Date(timeIntervalSince1970: row.double(11)),
                                      lastCopied: Date(timeIntervalSince1970: row.double(12)),
                                      copyCount: Int(row.int(13)), pinned: row.int(14) != 0,
                                      ocrState: ocr, embedState: embed, ocrText: string(17)))
        }
        return records
    }
}

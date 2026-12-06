import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum ShelfStoreError: Error, LocalizedError, Equatable {
    case itemLimit
    case dropTooLarge
    case invalidFileURL
    case invalidLink
    case unsupportedImageExtension
    case unsafeStorage
    case invalidSavedList

    public var errorDescription: String? {
        switch self {
        case .itemLimit: "The shelf is full (500 items). Remove some items first."
        case .dropTooLarge: "This drop is larger than 20 MB."
        case .invalidFileURL: "This item is not a local file."
        case .invalidLink: "This link needs an absolute URL."
        case .unsupportedImageExtension: "This image format is not supported."
        case .unsafeStorage: "The shelf storage path is not a private folder or file."
        case .invalidSavedList: "The saved shelf list is invalid."
        }
    }
}

/// Synchronous, serialized storage. Call from a worker queue for disk/bookmark work; reading `items`
/// returns a value snapshot. No timers, watchers, or implicit refreshes run in the background.
public final class ShelfStore: @unchecked Sendable {
    public static let maximumItems = 500
    public static let maximumDropBytes = 20 * 1024 * 1024
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff", "heic", "heif", "gif", "webp", "bmp"]

    public let baseDirectory: URL
    public var dropsDirectory: URL { baseDirectory.appendingPathComponent("drops", isDirectory: true) }
    public var listURL: URL { baseDirectory.appendingPathComponent("shelf.json") }
    public var items: [ShelfItem] { lock.withLock { storedItems } }
    public var recoveredCorruptFileURL: URL? { lock.withLock { recoveredURL } }

    private let lock = NSLock()
    private let fileManager = FileManager()
    private let logger: @Sendable (String) -> Void
    private var storedItems: [ShelfItem] = []
    private var recoveredURL: URL?

    /// The directory is mandatory so callers, including debug tools, choose the storage location explicitly.
    public init(baseDirectory: URL, logger: @escaping @Sendable (String) -> Void = { NSLog("%@", $0) }) throws {
        guard baseDirectory.isFileURL else { throw ShelfStoreError.unsafeStorage }
        self.baseDirectory = baseDirectory.standardizedFileURL
        self.logger = logger
        try prepareDirectories()
        try load()
    }

    /// Repeated files keep their original identity and position, including at the item cap.
    @discardableResult
    public func addFile(_ url: URL, at date: Date = Date()) throws -> ShelfItem {
        try lock.withLock {
            guard url.isFileURL else { throw ShelfStoreError.invalidFileURL }
            let canonical = canonicalFileURL(url)
            // The saved path catches most repeats without touching the disk; resolving up to 500 bookmarks is the fallback.
            if let existing = storedItems.first(where: { $0.kind == .file && $0.path == canonical.path }) {
                return existing
            }
            let resourceID = fileIdentifier(canonical)
            if let existing = storedItems.first(where: { item in
                guard item.kind == .file else { return false }
                // A saved path that's still there is already canonical; only items whose path is gone pay for a
                // bookmark resolve, so a big drop on a full shelf doesn't resolve every bookmark for every file.
                let existingCanonical: URL
                if let path = item.path, fileManager.fileExists(atPath: path) {
                    existingCanonical = URL(fileURLWithPath: path)
                } else {
                    guard let existingURL = resolvedFile(item).url else { return false }
                    existingCanonical = canonicalFileURL(existingURL)
                }
                if existingCanonical.path == canonical.path { return true }
                guard let resourceID, let existingID = fileIdentifier(existingCanonical) else { return false }
                return resourceID.isEqual(existingID)
            }) { return existing }
            try checkCapacity()
            let item = ShelfItem(kind: .file, addedAt: date, path: canonical.path,
                                 bookmark: makeBookmark(canonical),
                                 isMissing: !fileManager.fileExists(atPath: canonical.path))
            try commit(storedItems + [item])
            return item
        }
    }

    @discardableResult
    public func addLink(_ url: URL, at date: Date = Date()) throws -> ShelfItem {
        try lock.withLock {
            let link = try Self.normalizedLink(url)
            if let existing = storedItems.first(where: { $0.kind == .link && $0.linkURL == link }) { return existing }
            try checkCapacity()
            let item = ShelfItem(kind: .link, addedAt: date, linkURL: link)
            try commit(storedItems + [item])
            return item
        }
    }

    @discardableResult
    public func addText(_ text: String, at date: Date = Date()) throws -> ShelfItem {
        try lock.withLock {
            try addDrop(Data(text.utf8), kind: .text, fileExtension: "txt", at: date)
        }
    }

    /// Stores bytes unchanged. The app's pasteboard adapter converts TIFF to PNG before calling this;
    /// callers preserving an original format must supply its extension from `imageExtensions`.
    @discardableResult
    public func addImage(_ data: Data, fileExtension: String = "png", at date: Date = Date()) throws -> ShelfItem {
        try lock.withLock {
            let ext = fileExtension.lowercased()
            guard Self.imageExtensions.contains(ext) else { throw ShelfStoreError.unsupportedImageExtension }
            return try addDrop(data, kind: .image, fileExtension: ext, at: date)
        }
    }

    /// Resolves bookmarks without UI or mounting volumes, then falls back to the saved path.
    /// Call on show and after drops, never from a timer.
    public func refreshMissing() throws {
        try lock.withLock {
            var updated = storedItems
            for index in updated.indices {
                switch updated[index].kind {
                case .file:
                    let resolution = resolvedFile(updated[index])
                    updated[index].isMissing = resolution.url.map { !fileManager.fileExists(atPath: $0.path) } ?? true
                    if let url = resolution.url, !updated[index].isMissing {
                        let canonical = canonicalFileURL(url)
                        if resolution.stale || updated[index].path != canonical.path || updated[index].bookmark == nil {
                            updated[index].bookmark = makeBookmark(canonical) ?? updated[index].bookmark
                        }
                        updated[index].path = canonical.path
                    }
                case .text, .image:
                    let url = try ownedDropURL(updated[index])
                    updated[index].isMissing = !fileManager.fileExists(atPath: url.path)
                case .link:
                    break
                }
            }
            if updated != storedItems { try commit(updated) }
        }
    }

    /// Where a file item is right now: its bookmark (which follows a rename or move), else its saved path; nil when
    /// neither is there. Doesn't change the store, so a drag can ask on the spot without waiting for a refresh.
    public static func currentFileURL(_ item: ShelfItem) -> URL? {
        guard item.kind == .file, let url = resolvedFile(item, fileManager: FileManager()).url,
              FileManager().fileExists(atPath: url.path) else { return nil }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// A URL for drag-out. Missing items have no URL; links return their web URL.
    public func url(for item: ShelfItem) -> URL? {
        lock.withLock {
            guard let current = storedItems.first(where: { $0.id == item.id }), !current.isMissing else { return nil }
            switch current.kind {
            case .file: return current.path.map { URL(fileURLWithPath: $0) }
            case .text, .image: return try? ownedDropURL(current)
            case .link: return current.linkURL.flatMap(URL.init(string:))
            }
        }
    }

    public func remove(ids: Set<UUID>) throws {
        try lock.withLock {
            let removed = storedItems.filter { ids.contains($0.id) }
            guard !removed.isEmpty else { return }
            // Persist the removal first, so a failed save never leaves rows referring to deleted drops.
            try commit(storedItems.filter { !ids.contains($0.id) })
            try deleteDrops(removed)
        }
    }

    public func remove(id: UUID) throws { try remove(ids: [id]) }

    public func clear() throws {
        try lock.withLock {
            let removed = storedItems
            try commit([])
            var failure: Error?
            do { try deleteDrops(removed) } catch { failure = error }
            // Drops no row refers to any more (a damaged list was set aside with its drops still here) go too.
            do { try deleteUnreferencedDrops() } catch { failure = failure ?? error }
            if let failure { throw failure }
        }
    }

    public func save() throws {
        try lock.withLock { try writeList(storedItems) }
    }

    public func load() throws {
        // Logging happens outside the lock: a caller may inspect the store from its diagnostic handler.
        let recovered: URL? = try lock.withLock {
            try prepareDirectories()
            guard fileManager.fileExists(atPath: listURL.path) else {
                try commit([])
                return nil
            }
            try requireRegularFile(listURL)
            // A read that fails (permissions, I/O) isn't a damaged list: it's thrown, so the next try can succeed with
            // the list untouched. Only what can't be decoded or validated is set aside.
            let data = try Data(contentsOf: listURL)
            let loaded: [ShelfItem]
            do {
                loaded = try JSONDecoder().decode([ShelfItem].self, from: data)
                try validate(loaded)
            } catch {
                let suffix = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)"
                let bad = baseDirectory.appendingPathComponent("shelf.json.bad-\(suffix)")
                try fileManager.moveItem(at: listURL, to: bad)
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bad.path)
                recoveredURL = bad
                try commit([])
                return bad
            }
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: listURL.path)
            storedItems = loaded
            return nil
        }
        if let recovered { logger("Shelf list could not be read; preserved at \(recovered.path). Starting empty.") }
    }

    private func addDrop(_ data: Data, kind: ShelfItem.Kind, fileExtension: String, at date: Date) throws -> ShelfItem {
        guard data.count <= Self.maximumDropBytes else { throw ShelfStoreError.dropTooLarge }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let existing = storedItems.first(where: { $0.kind == kind && $0.contentHash == hash }) { return existing }
        try checkCapacity()
        let id = UUID()
        let item = ShelfItem(id: id, kind: kind, addedAt: date, storedFileName: "\(id.uuidString).\(fileExtension)",
                             contentHash: hash)
        try prepareDirectories()
        let destination = try ownedDropURL(item)
        try writePrivate(data, to: destination)
        do {
            try commit(storedItems + [item])
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
        return item
    }

    private func checkCapacity() throws {
        guard storedItems.count < Self.maximumItems else { throw ShelfStoreError.itemLimit }
    }

    private func commit(_ items: [ShelfItem]) throws {
        try writeList(items)
        storedItems = items
    }

    private func writeList(_ items: [ShelfItem]) throws {
        try prepareDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writePrivate(encoder.encode(items), to: listURL)
    }

    /// Stage privately before the atomic replacement, so even the first published list is mode 0600.
    private func writePrivate(_ data: Data, to destination: URL) throws {
        if fileManager.fileExists(atPath: destination.path) { try requireRegularFile(destination) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".shelf-write-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary, options: .usingNewMetadataOnly)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    private func prepareDirectories() throws {
        for directory in [baseDirectory, dropsDirectory] {
            // Do not follow a substituted drops/ symlink when writing or deleting owned content.
            if let attributes = try? fileManager.attributesOfItem(atPath: directory.path) {
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw ShelfStoreError.unsafeStorage }
            } else {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
            }
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    private func requireRegularFile(_ url: URL) throws {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ShelfStoreError.unsafeStorage }
    }

    private func ownedDropURL(_ item: ShelfItem) throws -> URL {
        guard item.kind == .text || item.kind == .image, let name = item.storedFileName,
              !name.contains("/"), !name.contains("\\"),
              name.hasPrefix(item.id.uuidString + ".") else { throw ShelfStoreError.invalidSavedList }
        let ext = String(name.dropFirst(item.id.uuidString.count + 1))
        guard item.kind == .text ? ext == "txt" : Self.imageExtensions.contains(ext) else {
            throw ShelfStoreError.invalidSavedList
        }
        return dropsDirectory.appendingPathComponent(name)
    }

    /// Tries every drop, so one that can't go doesn't leave the rest behind, then throws the first problem.
    private func deleteDrops(_ items: [ShelfItem]) throws {
        var failure: Error?
        for item in items where item.kind == .text || item.kind == .image {
            do { try deleteDrop(item) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    /// Only names the store itself makes (`<UUID>.txt`, `<UUID>.<image extension>`), only regular files or leaf
    /// symlinks (unlinked, never followed), and only those no current item refers to.
    private func deleteUnreferencedDrops() throws {
        try prepareDirectories()
        let referenced = Set(storedItems.compactMap(\.storedFileName))
        var failure: Error?
        for name in try fileManager.contentsOfDirectory(atPath: dropsDirectory.path) where !referenced.contains(name) {
            let ext = (name as NSString).pathExtension.lowercased()
            guard UUID(uuidString: (name as NSString).deletingPathExtension) != nil,
                  ext == "txt" || Self.imageExtensions.contains(ext) else { continue }
            let url = dropsDirectory.appendingPathComponent(name)
            let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeSymbolicLink else { continue }
            do { try fileManager.removeItem(at: url) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private func deleteDrop(_ item: ShelfItem) throws {
        try prepareDirectories()
        let url = try ownedDropURL(item)
        // Removing a leaf symlink unlinks the shelf entry, never its target.
        if (try? fileManager.attributesOfItem(atPath: url.path)) != nil {
            // Never recursively delete a directory substituted for a drop file.
            let type = try fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeSymbolicLink else { throw ShelfStoreError.unsafeStorage }
            try fileManager.removeItem(at: url)
        }
    }

    private func validate(_ items: [ShelfItem]) throws {
        guard items.count <= Self.maximumItems, Set(items.map(\.id)).count == items.count else {
            throw ShelfStoreError.invalidSavedList
        }
        for item in items {
            switch item.kind {
            case .file:
                guard let path = item.path, path.hasPrefix("/"), item.storedFileName == nil else {
                    throw ShelfStoreError.invalidSavedList
                }
            case .link:
                guard let string = item.linkURL, let url = URL(string: string), item.storedFileName == nil,
                      (try? Self.normalizedLink(url)) != nil else { throw ShelfStoreError.invalidSavedList }
            case .text, .image:
                _ = try ownedDropURL(item)
                guard let hash = item.contentHash, hash.count == 64,
                      hash.allSatisfy({ $0.isHexDigit }) else { throw ShelfStoreError.invalidSavedList }
            }
        }
    }

    private func canonicalFileURL(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    private func fileIdentifier(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    private func makeBookmark(_ url: URL) -> Data? {
        #if os(macOS)
        // A regular bookmark, not security scoped: Nookshaw is not sandboxed.
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        return nil
        #endif
    }

    private func resolvedFile(_ item: ShelfItem) -> (url: URL?, stale: Bool) {
        Self.resolvedFile(item, fileManager: fileManager)
    }

    private static func resolvedFile(_ item: ShelfItem, fileManager: FileManager) -> (url: URL?, stale: Bool) {
        #if os(macOS)
        if let bookmark = item.bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               fileManager.fileExists(atPath: url.path) {
                return (url, stale)
            }
        }
        #endif
        return (item.path.map { URL(fileURLWithPath: $0) }, false)
    }

    private static func normalizedLink(_ url: URL) throws -> String {
        guard !url.isFileURL, var parts = URLComponents(url: url.absoluteURL.standardized, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme, !scheme.isEmpty else { throw ShelfStoreError.invalidLink }
        parts.scheme = scheme.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.scheme == "http" || parts.scheme == "https" {
            guard let host = parts.host, !host.isEmpty else { throw ShelfStoreError.invalidLink }
            if (parts.scheme == "http" && parts.port == 80) || (parts.scheme == "https" && parts.port == 443) {
                parts.port = nil
            }
            if parts.path.isEmpty { parts.path = "/" }
        }
        guard let normalized = parts.url?.absoluteString else { throw ShelfStoreError.invalidLink }
        return normalized
    }
}

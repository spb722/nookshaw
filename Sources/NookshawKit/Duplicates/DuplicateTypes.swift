import Foundation

public struct DuplicateScope: Sendable {
    public var folders: [String]
    public var skippedFolders: [String]
    public var kinds: Set<FileKind>

    /// Pass the currently connected, chosen folders; an empty list scans nothing.
    public init(folders: [String], skippedFolders: [String] = [], kinds: Set<FileKind> = Set(FileKind.allCases)) {
        self.folders = folders
        self.skippedFolders = skippedFolders
        self.kinds = kinds
    }
}

public enum DuplicateGroupKind: String, Sendable, Codable { case exact, lookAlike }

public struct DuplicateMember: Sendable, Identifiable {
    public let id: Int64
    public let path: String
    public let kind: FileKind
    public let size: Int64
    public let mtime: Double
    public let inode: UInt64
    public let device: UInt64
    public let creationTime: Double?
    public var scannedHash: String?

    public init(id: Int64, path: String, kind: FileKind, size: Int64, mtime: Double, inode: UInt64,
                device: UInt64, creationTime: Double? = nil, scannedHash: String? = nil) {
        self.id = id; self.path = path; self.kind = kind; self.size = size; self.mtime = mtime
        self.inode = inode; self.device = device; self.creationTime = creationTime; self.scannedHash = scannedHash
    }
}

public struct DuplicateGroup: Sendable, Identifiable {
    public let kind: DuplicateGroupKind
    public let members: [DuplicateMember]
    public let keepID: Int64
    public var id: String { "\(kind.rawValue):\(members.map(\.id).sorted().map(String.init).joined(separator: ","))" }
    public var defaultSelectedIDs: Set<Int64> { kind == .exact ? Set(members.map(\.id)).subtracting([keepID]) : [] }
    public var suggestedBytesToFree: Int64 { members.filter { defaultSelectedIDs.contains($0.id) }.reduce(0) { $0 + $1.size } }

    public init(kind: DuplicateGroupKind, members: [DuplicateMember], preferredFolders: [String] = []) {
        precondition(members.count >= 2)
        self.kind = kind; self.members = members
        self.keepID = Self.suggestedKeep(in: members, preferredFolders: preferredFolders)!.id
    }

    public static func suggestedKeep(in members: [DuplicateMember], preferredFolders: [String] = []) -> DuplicateMember? {
        func preference(_ member: DuplicateMember) -> Int {
            preferredFolders.filter { folder in
                IndexStore.pathRanges(under: folder).contains { member.path >= $0.from && member.path < $0.to }
            }.map(\.count).max() ?? 0
        }
        return members.min { a, b in
            let ap = preference(a), bp = preference(b)
            if ap != bp { return ap > bp }
            let at = a.creationTime ?? a.mtime, bt = b.creationTime ?? b.mtime
            if at != bt { return at < bt }
            if a.path.count != b.path.count { return a.path.count < b.path.count }
            if a.path != b.path { return a.path < b.path }
            return a.id < b.id
        }
    }
}

public struct DuplicateSkippedCounts: Sendable {
    public var stale = 0
    public var cloudOnly = 0
    public var hardLinks = 0
    public var unreadable = 0
    public var withoutVector = 0
    public var multipleVectors = 0
    public var invalidVectors = 0
    public init() {}
}

public struct DuplicateProgress: Sendable {
    public enum Phase: String, Sendable { case scope, quickHash, fullHash, lookAlikes, waiting, finished }
    public let phase: Phase
    public let completed: Int
    public let total: Int
    public let waitingReason: String?
    public init(phase: Phase, completed: Int, total: Int, waitingReason: String? = nil) {
        self.phase = phase; self.completed = completed; self.total = total; self.waitingReason = waitingReason
    }
}

public struct DuplicateReport: Sendable {
    public var groups: [DuplicateGroup] = []
    public var skipped = DuplicateSkippedCounts()
    public var cancelled = false
    public var comparisonsTruncated = false
    /// Numeric work buffers only (vectors, scores, retained pairs); excludes SQLite caches and result metadata.
    public var peakBufferBytes = 0
    public var candidateCount = 0
    public init() {}
    public var defaultSelectedIDs: Set<Int64> { groups.reduce(into: []) { $0.formUnion($1.defaultSelectedIDs) } }
    public var suggestedBytesToFree: Int64 { groups.reduce(0) { $0 + $1.suggestedBytesToFree } }
}

/// A scan owns one control. Call wake() after a power-policy change, or cancel() from any thread.
public final class DuplicateScanControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var generation: UInt64 = 0
    public init() {}
    public func cancel() { condition.lock(); cancelled = true; generation &+= 1; condition.broadcast(); condition.unlock() }
    public func wake() { condition.lock(); generation &+= 1; condition.broadcast(); condition.unlock() }
    public var isCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }

    func checkpoint(shouldPause: () -> String?, waiting: (String) -> Void) throws {
        while true {
            condition.lock()
            let observed = generation, stopped = cancelled
            condition.unlock()
            if stopped { throw DuplicateScanError.cancelled }
            guard let reason = shouldPause() else { return }
            waiting(reason)
            condition.lock()
            // A wake between reading policy and waiting must not be lost.
            if generation == observed && !cancelled { condition.wait() }
            condition.unlock()
        }
    }
}

public enum DuplicateScanError: Error { case cancelled, changedFile, invalidThreshold, trashUnavailable }

import Foundation

public struct DuplicateTrashResult: Sendable {
    public struct Moved: Sendable { public let member: DuplicateMember; public let trashURL: URL }
    public struct Skipped: Sendable { public let member: DuplicateMember; public let reason: String }
    public var moved: [Moved] = []
    public var skipped: [Skipped] = []
    public var bytesFreed: Int64 { moved.reduce(0) { $0 + $1.member.size } }
    public init() {}
}

/// The caller presents count/bytes and obtains confirmation before calling move. There is no permanent-delete path.
public struct DuplicateTrash {
    private let access: DuplicateFileAccess
    public init(access: DuplicateFileAccess = DuplicateFileAccess()) { self.access = access }

    public func move(report: DuplicateReport, selectedIDs: Set<Int64>) -> DuplicateTrashResult {
        var result = DuplicateTrashResult()
        var members: [Int64: DuplicateMember] = [:]
        var blocked: [Int64: String] = [:]
        for group in report.groups {
            for member in group.members { members[member.id] = member }
            let selected = group.members.filter { selectedIDs.contains($0.id) }
            if selected.count == group.members.count {
                for member in selected { blocked[member.id] = "At least one copy must stay" }
            }
        }
        if report.cancelled {
            for id in selectedIDs.sorted() {
                if let member = members[id] { result.skipped.append(.init(member: member, reason: "Scan was cancelled")) }
            }
            return result
        }
        // A kept copy is re-hashed once per move, not once per selected file: trashing 9 of 10 copies of a big video
        // would otherwise read the keeper 9 times. It's still re-stat'ed (`matches`) before every trash.
        var keptHashes: [Int64: String] = [:]
        for id in selectedIDs.sorted() {
            guard let member = members[id] else { continue }
            do {
                if let reason = blocked[id] { throw TrashFailure(reason: reason) }
                guard access.matches(member), access.isLocal(member.path) else { throw TrashFailure(reason: "File changed or is unavailable") }
                // A file may occur in an exact group and a look-alike group. Enforce the keep invariant in every group.
                for group in report.groups where group.members.contains(where: { $0.id == id }) {
                    let kept = group.members.filter { !selectedIDs.contains($0.id) }
                    guard let keeper = kept.first(where: { access.matches($0) && access.isLocal($0.path) }) else {
                        throw TrashFailure(reason: "Kept copy changed or is unavailable")
                    }
                    if group.kind == .exact {
                        let current = try access.hash(member, quick: false, checkpoint: {})
                        let keptHash = try keptHashes[keeper.id] ?? access.hash(keeper, quick: false, checkpoint: {})
                        keptHashes[keeper.id] = keptHash
                        guard current == keptHash, current == member.scannedHash, keptHash == keeper.scannedHash else {
                            throw TrashFailure(reason: "Content no longer matches the scanned exact group")
                        }
                        guard access.matches(keeper) else { throw TrashFailure(reason: "Kept copy changed") }
                    }
                }
                guard access.matches(member), access.isLocal(member.path) else { throw TrashFailure(reason: "File changed during re-check") }
                #if os(macOS)
                var destination: NSURL?
                try FileManager.default.trashItem(at: URL(fileURLWithPath: member.path), resultingItemURL: &destination)
                guard let destination else { throw TrashFailure(reason: "System Trash did not return a destination") }
                result.moved.append(.init(member: member, trashURL: destination as URL))
                #else
                throw DuplicateScanError.trashUnavailable
                #endif
            } catch {
                result.skipped.append(.init(member: member, reason: (error as? TrashFailure)?.reason ?? String(describing: error)))
            }
        }
        return result
    }
    private struct TrashFailure: Error { let reason: String }
}

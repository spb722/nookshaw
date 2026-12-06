import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// File access is injectable so tests can count opens and simulate an evicted provider file without downloading it.
public struct DuplicateFileAccess {
    public var isLocal: (String) -> Bool
    public var open: (URL) throws -> FileHandle
    public init(isLocal: ((String) -> Bool)? = nil,
                open: @escaping (URL) throws -> FileHandle = { try FileHandle(forReadingFrom: $0) }) {
        self.isLocal = isLocal ?? { path in
            guard let info = FileSystem.info(of: path) else { return false }
            return !info.dataless
        }
        self.open = open
    }

    func matches(_ member: DuplicateMember) -> Bool {
        guard let current = FileSystem.info(of: member.path), current.isRegular, !current.dataless else { return false }
        return current.size == member.size && current.mtime == member.mtime && current.inode == member.inode
            && current.device == member.device
    }

    func hash(_ member: DuplicateMember, quick: Bool, checkpoint: () throws -> Void) throws -> String {
        try checkpoint()
        guard matches(member), isLocal(member.path) else { throw DuplicateScanError.changedFile }
        let handle = try open(URL(fileURLWithPath: member.path))
        defer { try? handle.close() }
        var hash = SHA256()
        if quick {
            hash.update(data: try handle.read(upToCount: 64 << 10) ?? Data())
            if member.size > 64 << 10 {
                try checkpoint()
                try handle.seek(toOffset: UInt64(max(64 << 10, member.size - (64 << 10))))
                hash.update(data: try handle.read(upToCount: 64 << 10) ?? Data())
            }
        } else {
            var read: Int64 = 0
            while true {
                try checkpoint()
                let data = try handle.read(upToCount: 1 << 20) ?? Data()
                if data.isEmpty { break }
                read += Int64(data.count)
                hash.update(data: data)
            }
            guard read == member.size else { throw DuplicateScanError.changedFile }
        }
        guard matches(member), isLocal(member.path) else { throw DuplicateScanError.changedFile }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

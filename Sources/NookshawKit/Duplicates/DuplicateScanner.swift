import Foundation

/// Run synchronously on a dedicated serial queue; search and indexing keep their own connections.
public final class DuplicateScanner {
    // Not calibrated on labeled pictures (task 2.4, skipped by user decision 2026-10-20): 0.95 stays the default,
    // and Settings → Duplicates tunes it from 0.90 to 0.99.
    public static let defaultThreshold: Float = 0.95
    public static let tileRows = 1024
    public static let neighborLimit = 200
    /// Fixed numeric-work budget: two float32 tiles, fp16 input blobs, scores and at most 250k retained pairs.
    /// Always paging vectors (even below 60k) keeps these buffers below 32 MiB independently of index size.
    /// File metadata, the final report and SQLite's cache are separate and grow with the number of files/results.
    public static let bufferLimitBytes = 32 << 20
    static let pairLimit = 250_000
    private let indexFile: URL
    private let access: DuplicateFileAccess

    public init(store: IndexStore, access: DuplicateFileAccess = DuplicateFileAccess()) {
        indexFile = store.file; self.access = access
    }

    public func scan(scope: DuplicateScope, threshold: Float = DuplicateScanner.defaultThreshold,
                     preferredFolders: [String] = [], control: DuplicateScanControl = DuplicateScanControl(),
                     shouldPause: () -> String? = { nil },
                     progress: (DuplicateProgress) -> Void = { _ in }) throws -> DuplicateReport {
        guard threshold.isFinite && (0.90...0.99).contains(threshold) else { throw DuplicateScanError.invalidThreshold }
        var report = DuplicateReport()
        var phase = DuplicateProgress.Phase.scope, completed = 0, total = 0
        func notify() { progress(.init(phase: phase, completed: completed, total: total)) }
        func checkpoint() throws {
            try control.checkpoint(shouldPause: shouldPause) { reason in
                progress(.init(phase: .waiting, completed: completed, total: total, waitingReason: reason))
            }
        }
        do {
            let snapshot = try DuplicateIndexSnapshot(file: indexFile)
            var members: [Int64: DuplicateMember] = [:]
            var buckets: [Int64: [Int64]] = [:]
            var candidates: [String: [DuplicateVectorCandidate]] = [:]
            var identities = Set<String>()
            try snapshot.files(scope: scope) { file, vectorCount, segmentID, modality in
                if control.isCancelled { throw DuplicateScanError.cancelled }
                total += 1
                guard let info = FileSystem.info(of: file.path), info.isRegular,
                      info.size == file.size, info.mtime == file.mtime,
                      info.inode == file.inode, info.device == file.device else { report.skipped.stale += 1; return }
                guard !info.dataless && access.isLocal(file.path) else { report.skipped.cloudOnly += 1; return }
                guard identities.insert("\(file.device):\(file.inode)").inserted else { report.skipped.hardLinks += 1; return }
                let created = (try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.creationDateKey]))?.creationDate
                members[file.id] = DuplicateMember(id: file.id, path: file.path, kind: file.kind, size: file.size,
                    mtime: file.mtime, inode: file.inode, device: file.device, creationTime: created?.timeIntervalSince1970)
                buckets[file.size, default: []].append(file.id)
                guard [.image, .screenshot, .doc, .pdf].contains(file.kind) else { return }
                guard vectorCount > 0 else { report.skipped.withoutVector += 1; return }
                guard vectorCount == 1 else { report.skipped.multipleVectors += 1; return }
                guard Modality(rawValue: modality) != nil, modality != Modality.none.rawValue else {
                    report.skipped.invalidVectors += 1; return
                }
                candidates["\(file.kind.rawValue):\(modality)", default: []].append(.init(fileID: file.id, segmentID: segmentID))
            }
            report.candidateCount = members.count
            notify()
            var exactMembership: [Int64: Int] = [:]
            for size in buckets.keys.sorted() {
                guard let ids = buckets[size], ids.count > 1 else { continue }
                phase = .quickHash; total = ids.count; completed = 0; notify()
                var quick: [String: [Int64]] = [:]
                for id in ids {
                    try checkpoint()
                    do { quick[try access.hash(members[id]!, quick: true, checkpoint: checkpoint), default: []].append(id) }
                    catch DuplicateScanError.cancelled { throw DuplicateScanError.cancelled }
                    catch DuplicateScanError.changedFile { report.skipped.stale += 1 }
                    catch { report.skipped.unreadable += 1 }
                    completed += 1; notify()
                }
                phase = .fullHash; completed = 0; total = quick.values.filter { $0.count > 1 }.reduce(0) { $0 + $1.count }; notify()
                for key in quick.keys.sorted() {
                    guard let tied = quick[key], tied.count > 1 else { continue }
                    var full: [String: [Int64]] = [:]
                    for id in tied {
                        try checkpoint()
                        do {
                            let hash = try access.hash(members[id]!, quick: false, checkpoint: checkpoint)
                            members[id]!.scannedHash = hash
                            full[hash, default: []].append(id)
                        } catch DuplicateScanError.cancelled { throw DuplicateScanError.cancelled }
                        catch DuplicateScanError.changedFile { report.skipped.stale += 1 }
                        catch { report.skipped.unreadable += 1 }
                        completed += 1; notify()
                    }
                    for hash in full.keys.sorted() {
                        guard let matching = full[hash], matching.count > 1 else { continue }
                        for id in matching { exactMembership[id] = report.groups.count }
                        report.groups.append(.init(kind: .exact, members: matching.compactMap { members[$0] }, preferredFolders: preferredFolders))
                    }
                }
            }
            report.peakBufferBytes = 1 << 20
            phase = .lookAlikes; completed = 0; total = candidates.values.reduce(0) { $0 + $1.count }; notify()
            for key in candidates.keys.sorted() {
                guard let rows = candidates[key], rows.count > 1 else { continue }
                let result = try DuplicateVectorScoring.score(rows: rows, snapshot: snapshot, threshold: threshold,
                    exactMembership: exactMembership, checkpoint: checkpoint)
                report.peakBufferBytes = max(report.peakBufferBytes, result.peakBytes)
                report.comparisonsTruncated = report.comparisonsTruncated || result.truncated
                report.skipped.invalidVectors += result.invalidCount
                for cluster in DuplicateVectorScoring.clusters(pairs: result.pairs, exactMembership: exactMembership) {
                    report.groups.append(.init(kind: .lookAlike, members: cluster.compactMap { members[$0] }, preferredFolders: preferredFolders))
                }
                completed += rows.count; notify()
            }
            try checkpoint()
            phase = .finished; completed = total; notify()
            return report
        } catch DuplicateScanError.cancelled {
            report.groups = []
            report.cancelled = true
            return report
        }
    }
}

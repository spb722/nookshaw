import Foundation
import Testing
@testable import NookshawKit

final class DuplicateFixture {
    let root: URL
    let store: IndexStore
    var scope: DuplicateScope { .init(folders: [root.appendingPathComponent("files").path]) }
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawDuplicates-\(UUID().uuidString)")
        store = try IndexStore(directory: root.appendingPathComponent("index"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("files"), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    @discardableResult func add(_ name: String, bytes: Data = Data("same".utf8), kind: FileKind = .image,
                                vector: [Float]? = nil, modality: Modality = .image, sparseSize: Int? = nil) throws -> Int64 {
        let url = root.appendingPathComponent("files").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        if let sparseSize {
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(sparseSize)); try handle.close()
        }
        let info = try #require(FileSystem.info(of: url.path))
        let id = try store.insert(Candidate(path: url.path, kind: kind, size: info.size, mtime: info.mtime,
                                            inode: info.inode, device: info.device))
        if let vector { try store.addSegment(file: id, kind: kind == .doc ? .chunk : .image, modality: modality, vector: vector) }
        return id
    }
    func path(_ name: String) -> String { root.appendingPathComponent("files").appendingPathComponent(name).path }
    func scan(access: DuplicateFileAccess = .init(), threshold: Float = 0.95) throws -> DuplicateReport {
        try DuplicateScanner(store: store, access: access).scan(scope: scope, threshold: threshold)
    }
}

@Suite struct DuplicateScannerTests {
    @Test func scopeHonorsKindsSkippedFoldersAndPathBoundaries() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("keep/a", kind: .image)
        try fixture.add("keep/b", kind: .doc)
        try fixture.add("keep/skipped/c")
        try fixture.add("keeper/d")
        try fixture.add("keep/empty", bytes: Data())
        let scope = DuplicateScope(folders: [fixture.path("keep"), fixture.path("keep")],
                                   skippedFolders: [fixture.path("keep/skipped")], kinds: [.image])
        #expect(try fixture.store.duplicateFiles(scope: scope).map(\.path) == [fixture.path("keep/a")])
        #expect(try fixture.store.duplicateFiles(scope: .init(folders: [])).isEmpty)
    }

    @Test func identicalBytesAndDifferentMiddle() throws {
        let fixture = try DuplicateFixture()
        let data = Data(repeating: 42, count: 256 << 10)
        try fixture.add("a", bytes: data); try fixture.add("b", bytes: data)
        var changed = data; changed[128 << 10] = 43
        try fixture.add("c", bytes: changed)
        try fixture.add("empty-a", bytes: Data()); try fixture.add("empty-b", bytes: Data())
        let report = try fixture.scan()
        #expect(report.groups.count == 1)
        #expect(report.groups[0].kind == .exact)
        #expect(report.groups[0].members.map { URL(fileURLWithPath: $0.path).lastPathComponent }.sorted() == ["a", "b"])
        #expect(report.groups[0].members.allSatisfy { $0.scannedHash?.count == 64 })
    }

    @Test func uniqueSizeAndHardLinksAreNeverOpened() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a")
        try FileManager.default.linkItem(atPath: fixture.path("a"), toPath: fixture.path("b"))
        let info = try #require(FileSystem.info(of: fixture.path("b")))
        try fixture.store.insert(.init(path: fixture.path("b"), kind: .image, size: info.size, mtime: info.mtime, inode: info.inode, device: info.device))
        try fixture.add("unique", bytes: Data("long unique".utf8))
        var opens = 0
        let report = try fixture.scan(access: .init(open: { opens += 1; return try FileHandle(forReadingFrom: $0) }))
        #expect(opens == 0)
        #expect(report.groups.isEmpty)
        #expect(report.skipped.hardLinks == 1)
    }

    @Test func cloudAndStaleRowsSkipped() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); try fixture.add("cloud"); try fixture.add("changed")
        try Data("changed-size".utf8).write(to: URL(fileURLWithPath: fixture.path("changed")))
        var opened: [String] = []
        let report = try fixture.scan(access: .init(isLocal: { !$0.hasSuffix("/cloud") }, open: {
            opened.append($0.path); return try FileHandle(forReadingFrom: $0)
        }))
        #expect(opened.isEmpty)
        #expect(report.skipped.cloudOnly == 1)
        #expect(report.skipped.stale == 1)
    }

    @Test func cancellationDuringHashingDiscardsAllGroups() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); try fixture.add("b")
        let control = DuplicateScanControl()
        var opens = 0
        let scanner = DuplicateScanner(store: fixture.store, access: .init(open: {
            opens += 1; control.cancel(); return try FileHandle(forReadingFrom: $0)
        }))
        let report = try scanner.scan(scope: fixture.scope, control: control)
        #expect(report.cancelled)
        #expect(report.groups.isEmpty)
        #expect(opens == 1)
    }

    @Test func pauseWakesWithoutPollingAndRetainsResults() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); try fixture.add("b")
        let control = DuplicateScanControl(), policy = DuplicateTestPolicy()
        var waiting = 0
        let report = try DuplicateScanner(store: fixture.store).scan(scope: fixture.scope, control: control,
            shouldPause: { policy.reason }, progress: { update in
                if update.phase == .waiting {
                    waiting += 1
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { policy.resume(); control.wake() }
                }
            })
        #expect(waiting == 1)
        #expect(report.groups.count == 1)
        #expect(!report.cancelled)
    }

    @Test func cancelWakesPausedScan() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); try fixture.add("b")
        let control = DuplicateScanControl()
        let report = try DuplicateScanner(store: fixture.store).scan(scope: fixture.scope, control: control,
            shouldPause: { "on battery" }, progress: { update in if update.phase == .waiting { control.cancel() } })
        #expect(report.cancelled)
        #expect(report.groups.isEmpty)
    }

    @Test func quickHashDropsDifferentEndsWithoutFullReads() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a", bytes: Data(repeating: 1, count: 128 << 10))
        try fixture.add("b", bytes: Data(repeating: 2, count: 128 << 10))
        var opens = 0
        let report = try fixture.scan(access: .init(open: { opens += 1; return try FileHandle(forReadingFrom: $0) }))
        #expect(opens == 2)
        #expect(report.groups.isEmpty)
    }
}

final class DuplicateTestPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = true
    var reason: String? { lock.lock(); defer { lock.unlock() }; return paused ? "Low Power Mode" : nil }
    func resume() { lock.lock(); paused = false; lock.unlock() }
}

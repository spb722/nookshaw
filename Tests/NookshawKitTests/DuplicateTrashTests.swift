import Foundation
import Testing
@testable import NookshawKit

@Suite struct DuplicateTrashTests {
    func member(_ id: Int64, _ path: String, created: Double) -> DuplicateMember {
        .init(id: id, path: path, kind: .image, size: 10, mtime: 50, inode: UInt64(id), device: 1, creationTime: created)
    }

    @Test func keepTieBreaksAndDefaults() {
        let old = member(1, "/old/long/path", created: 1)
        let preferred = member(2, "/photos/a", created: 2)
        let morePreferred = member(3, "/photos/chosen/b", created: 3)
        #expect(DuplicateGroup.suggestedKeep(in: [old, preferred], preferredFolders: ["/photos"])?.id == 2)
        #expect(DuplicateGroup.suggestedKeep(in: [old, preferred, morePreferred], preferredFolders: ["/photos", "/photos/chosen"])?.id == 3)
        #expect(DuplicateGroup.suggestedKeep(in: [old, preferred])?.id == 1)
        let short = member(4, "/a", created: 1)
        #expect(DuplicateGroup.suggestedKeep(in: [old, short])?.id == 4)
        let exact = DuplicateGroup(kind: .exact, members: [old, preferred])
        #expect(exact.defaultSelectedIDs == [2])
        #expect(exact.suggestedBytesToFree == 10)
        #expect(DuplicateGroup(kind: .lookAlike, members: [old, preferred]).defaultSelectedIDs.isEmpty)
    }

    @Test func changedSelectedFileIsSkipped() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); let b = try fixture.add("b")
        let report = try fixture.scan()
        try Data("edit".utf8).write(to: URL(fileURLWithPath: fixture.path("b")))
        let result = DuplicateTrash().move(report: report, selectedIDs: [b])
        #expect(result.moved.isEmpty)
        #expect(result.skipped.count == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.path("b")))
    }

    @Test func changedContentWithPreservedSizeAndTimeIsSkipped() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a"); let b = try fixture.add("b")
        let report = try fixture.scan()
        var original = stat()
        #expect(lstat(fixture.path("b"), &original) == 0)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path("b")))
        try handle.write(contentsOf: Data("edit".utf8)); try handle.close()
        // Put back the exact timestamp, so only the content re-hash can catch the edit.
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), original.st_mtimespec]
        #expect(utimensat(AT_FDCWD, fixture.path("b"), &times, 0) == 0)
        let before = try #require(report.groups.first?.members.first { $0.id == b })
        #expect(FileSystem.info(of: fixture.path("b"))?.mtime == before.mtime)
        let result = DuplicateTrash().move(report: report, selectedIDs: [b])
        #expect(result.moved.isEmpty)
        #expect(result.skipped.count == 1)
    }

    @Test func missingKeeperBlocksGroupAndAllSelectedRefused() throws {
        let fixture = try DuplicateFixture()
        let a = try fixture.add("a"), b = try fixture.add("b")
        let report = try fixture.scan()
        let all = DuplicateTrash().move(report: report, selectedIDs: [a, b])
        #expect(all.moved.isEmpty)
        #expect(all.skipped.count == 2)
        try FileManager.default.removeItem(atPath: fixture.path("a"))
        let missing = DuplicateTrash().move(report: report, selectedIDs: [b])
        #expect(missing.moved.isEmpty)
        #expect(missing.skipped.count == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.path("b")))
    }

    #if os(macOS)
    @Test func systemTrashReturnsExistingDestination() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("keep"); let b = try fixture.add("Nookshaw-duplicate-test-\(UUID().uuidString)")
        let report = try fixture.scan()
        let selected = try #require(report.groups[0].members.first { $0.id == b })
        let result = DuplicateTrash().move(report: report, selectedIDs: [b])
        #expect(result.skipped.isEmpty)
        #expect(result.moved.count == 1)
        #expect(result.bytesFreed == selected.size)
        let moved = try #require(result.moved.first)
        #expect(!FileManager.default.fileExists(atPath: selected.path))
        #expect(FileManager.default.fileExists(atPath: moved.trashURL.path))
        // Restore only this test's own file so fixture cleanup doesn't leave test data in the user's Trash.
        try FileManager.default.moveItem(at: moved.trashURL, to: URL(fileURLWithPath: selected.path))
    }

    @Test func keeperIsHashedOncePerMove() throws {
        let fixture = try DuplicateFixture()
        let tag = "Nookshaw-duplicate-test-\(UUID().uuidString)"
        for n in 0..<4 { try fixture.add("\(tag)-\(n)") }
        let report = try fixture.scan()
        let group = try #require(report.groups.first)
        let selected = Set(group.members.map(\.id)).subtracting([group.keepID])
        #expect(selected.count == 3)
        var opened: [String] = []
        let access = DuplicateFileAccess(open: { opened.append($0.path); return try FileHandle(forReadingFrom: $0) })
        let result = DuplicateTrash(access: access).move(report: report, selectedIDs: selected)
        #expect(result.skipped.isEmpty)
        #expect(result.moved.count == 3)
        // Each selected file once, and the kept copy once, not once per selected file.
        let keeper = try #require(group.members.first { $0.id == group.keepID })
        #expect(opened.count == 4)
        #expect(opened.filter { $0 == keeper.path }.count == 1)
        for moved in result.moved {
            try FileManager.default.moveItem(at: moved.trashURL, to: URL(fileURLWithPath: moved.member.path))
        }
    }
    #endif
}

import Foundation
import Testing
@testable import NookshawKit

@Suite struct ShelfStoreTests {
    private struct Fixture {
        let root: URL
        let store: ShelfStore
        let fm = FileManager.default

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("Nookshaw-ShelfTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try ShelfStore(baseDirectory: root.appendingPathComponent("Shelf"), logger: { _ in })
        }

        func source(_ name: String = "source.txt", data: Data = Data("original user file".utf8)) throws -> URL {
            let url = root.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }

        func reopen() throws -> ShelfStore { try ShelfStore(baseDirectory: store.baseDirectory, logger: { _ in }) }
        func cleanup() { try? fm.removeItem(at: root) }
        func drops() throws -> [String] { try fm.contentsOfDirectory(atPath: store.dropsDirectory.path) }
        func mode(_ url: URL) throws -> Int {
            (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue & 0o777
        }
    }

    @Test func allKindsRoundTripInDropOrderAndKeepOriginalBytes() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let addedAt = Date(timeIntervalSince1970: 1000)
        let file = try f.store.addFile(source, at: addedAt)
        let link = try f.store.addLink(URL(string: "https://example.com/path?q=1#part")!, at: addedAt)
        let text = try f.store.addText("First line\nSecond line 🐈", at: addedAt)
        let imageBytes = Data([0, 1, 2, 255])
        let image = try f.store.addImage(imageBytes, fileExtension: "PNG", at: addedAt)
        let expected = [file, link, text, image]
        #expect(f.store.items == expected)
        #expect(try f.reopen().items == expected)
        #expect(file.path == source.resolvingSymlinksInPath().standardizedFileURL.path)
        #if os(macOS)
        #expect(file.bookmark != nil)
        #endif
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
        #expect(try f.drops().count == 2)
        #expect(try String(contentsOf: #require(f.store.url(for: text)), encoding: .utf8) == "First line\nSecond line 🐈")
        #expect(try Data(contentsOf: #require(f.store.url(for: image))) == imageBytes)
        #expect(f.store.url(for: link)?.absoluteString == link.linkURL)
        #expect(expected.allSatisfy { $0.addedAt == addedAt && !$0.isMissing })
    }

    @Test func foldersAreReferencesAndNeverCopied() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let folder = f.root.appendingPathComponent("user-folder")
        try f.fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: folder.appendingPathComponent("child"))
        let item = try f.store.addFile(folder)
        #expect(item.kind == .file)
        #expect(!item.isMissing)
        #expect(try f.drops().isEmpty)
        try f.store.remove(id: item.id)
        #expect(f.fm.fileExists(atPath: folder.appendingPathComponent("child").path))
    }

    @Test func sameFileAndSymlinkAndStandardizedPathDeduplicate() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let symlink = f.root.appendingPathComponent("alias.txt")
        try f.fm.createSymbolicLink(at: symlink, withDestinationURL: source)
        let first = try f.store.addFile(source)
        #expect(try f.store.addFile(source).id == first.id)
        #expect(try f.store.addFile(symlink).id == first.id)
        #expect(try f.store.addFile(f.root.appendingPathComponent("./source.txt")).id == first.id)
        #expect(try f.reopen().addFile(symlink).id == first.id)
        #expect(f.store.items.count == 1)
    }

    @Test func hardLinksDeduplicateByResourceIdentifier() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let alias = f.root.appendingPathComponent("hard-link")
        try f.fm.linkItem(at: source, to: alias)
        let first = try f.store.addFile(source)
        #expect(try f.store.addFile(alias).id == first.id)
        #expect(f.store.items.count == 1)
    }

    @Test func normalizedLinksDeduplicateWithoutFoldingPathOrQueryCase() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let first = try f.store.addLink(URL(string: "HTTPS://EXAMPLE.COM:443")!)
        #expect(first.linkURL == "https://example.com/")
        #expect(try f.store.addLink(URL(string: "https://example.com/")!).id == first.id)
        let path = try f.store.addLink(URL(string: "https://example.com/Case?q=A")!)
        #expect(try f.store.addLink(URL(string: "https://example.com/case?q=A")!).id != path.id)
        #expect(try f.store.addLink(URL(string: "https://example.com/Case?q=a")!).id != path.id)
    }

    @Test func identicalTextAndImageContentDeduplicateAcrossRestarts() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("abc")
        #expect(text.contentHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(try f.store.addText("abc").id == text.id)
        let image = try f.store.addImage(Data([1, 2, 3]), fileExtension: "tiff")
        #expect(try f.store.addImage(Data([1, 2, 3]), fileExtension: "png").id == image.id)
        let reopened = try f.reopen()
        #expect(try reopened.addText("abc").id == text.id)
        #expect(try reopened.addImage(Data([1, 2, 3])).id == image.id)
        #expect(try f.drops().count == 2)
    }

    @Test func dropSizeLimitIncludesBoundaryAndCountsUTF8Bytes() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let maximum = ShelfStore.maximumDropBytes
        let data = Data(repeating: 9, count: maximum)
        let accepted = try f.store.addImage(data)
        #expect(try Data(contentsOf: #require(f.store.url(for: accepted))).count == maximum)
        #expect(throws: ShelfStoreError.dropTooLarge) {
            try f.store.addImage(Data(repeating: 9, count: maximum + 1))
        }
        let text = String(repeating: "é", count: maximum / 2)
        let acceptedText = try f.store.addText(text)
        #expect(try Data(contentsOf: #require(f.store.url(for: acceptedText))).count == maximum)
        #expect(throws: ShelfStoreError.dropTooLarge) { try f.store.addText(text + "a") }
        #expect(f.store.items.count == 2)
        #expect(try f.drops().count == 2)
    }

    @Test func capRefusesNewItemsButAllowsDuplicates() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("existing")
        for index in 1..<ShelfStore.maximumItems {
            try f.store.addLink(URL(string: "https://example.com/\(index)")!)
        }
        #expect(f.store.items.count == 500)
        #expect(try f.store.addText("existing").id == text.id)
        #expect(throws: ShelfStoreError.itemLimit) { try f.store.addText("new") }
        #expect(throws: ShelfStoreError.itemLimit) { try f.store.addImage(Data([2])) }
        #expect(throws: ShelfStoreError.itemLimit) { try f.store.addFile(f.root.appendingPathComponent("new")) }
        #expect(throws: ShelfStoreError.itemLimit) { try f.store.addLink(URL(string: "https://example.org/")!) }
        #expect(try f.drops().count == 1)
        #expect(try f.reopen().items.count == 500)
        try f.store.remove(id: text.id)
        try f.store.addText("new")
        #expect(f.store.items.count == 500)
    }

    @Test func permissionsStayPrivateAfterAtomicReplacements() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("private")
        let image = try f.store.addImage(Data([3]))
        try f.store.save()
        #expect(try f.mode(f.store.baseDirectory) == 0o700)
        #expect(try f.mode(f.store.dropsDirectory) == 0o700)
        for url in [f.store.listURL, try #require(f.store.url(for: text)), try #require(f.store.url(for: image))] {
            #expect(try f.mode(url) == 0o600)
        }
        let files = try f.fm.contentsOfDirectory(atPath: f.store.baseDirectory.path)
        #expect(Set(files) == ["drops", "shelf.json"])
        #expect(try f.reopen().items == f.store.items)
    }

    @Test func corruptListIsPreservedAndReplacedWithAnEmptyList() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("recoverable")
        let corrupt = Data("{broken-json".utf8)
        try corrupt.write(to: f.store.listURL)
        let recovered = try f.reopen()
        #expect(recovered.items.isEmpty)
        let backup = try #require(recovered.recoveredCorruptFileURL)
        #expect(backup.lastPathComponent.hasPrefix("shelf.json.bad-"))
        #expect(try Data(contentsOf: backup) == corrupt)
        #expect(try f.mode(backup) == 0o600)
        #expect(try f.reopen().items.isEmpty)
        // Recovery never guesses which old drops are safe to discard.
        #expect(f.fm.fileExists(atPath: try #require(f.store.url(for: text)).path))
        try recovered.addText("new")
        #expect(recovered.items.count == 1)
    }

    @Test func deletedAndRestoredFileRefreshesAndMissingItemsCannotDrag() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let file = try f.store.addFile(source)
        try f.fm.removeItem(at: source)
        // State is unchanged until explicitly refreshed.
        #expect(!f.store.items[0].isMissing)
        try f.store.refreshMissing()
        #expect(f.store.items[0].isMissing)
        #expect(f.store.url(for: file) == nil)
        #expect(try f.reopen().items[0].isMissing)
        try Data("restored".utf8).write(to: source)
        try f.store.refreshMissing()
        #expect(!f.store.items[0].isMissing)
        #expect(f.store.url(for: file) == source.resolvingSymlinksInPath().standardizedFileURL)
    }

    #if os(macOS)
    @Test func bookmarkFollowsRenameAcrossRestartAndDedupe() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let file = try f.store.addFile(source)
        let renamed = f.root.appendingPathComponent("renamed.txt")
        try f.fm.moveItem(at: source, to: renamed)
        let reopened = try f.reopen()
        #expect(try reopened.addFile(renamed).id == file.id)
        try reopened.refreshMissing()
        #expect(reopened.items.count == 1)
        #expect(!reopened.items[0].isMissing)
        #expect(reopened.items[0].path == renamed.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(reopened.url(for: file)?.lastPathComponent == "renamed.txt")
        #expect(try f.reopen().items == reopened.items)
    }
    #endif

    @Test func missingPathCanBeAddedAndAppearLater() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.root.appendingPathComponent("later.txt")
        let file = try f.store.addFile(source)
        #expect(file.isMissing)
        try Data("now present".utf8).write(to: source)
        try f.store.refreshMissing()
        #expect(!f.store.items[0].isMissing)
        #if os(macOS)
        #expect(f.store.items[0].bookmark != nil)
        #endif
    }

    @Test func missingOwnedDropIsMarkedAndCanStillBeRemoved() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("temporary")
        try f.fm.removeItem(at: #require(f.store.url(for: text)))
        try f.store.refreshMissing()
        #expect(f.store.items[0].isMissing)
        #expect(f.store.url(for: text) == nil)
        try f.store.remove(id: text.id)
        #expect(f.store.items.isEmpty)
    }

    @Test func removeAndClearDeleteOnlyOwnedDropsAndPersist() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let file = try f.store.addFile(source)
        let text = try f.store.addText("remove")
        let image = try f.store.addImage(Data([7]))
        let link = try f.store.addLink(URL(string: "https://example.com")!)
        try f.store.remove(ids: [file.id, text.id])
        #expect(f.store.items.map(\.id) == [image.id, link.id])
        #expect(try f.drops().count == 1)
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
        #expect(try f.reopen().items == f.store.items)
        try f.store.remove(id: UUID())
        try f.store.clear()
        try f.store.clear()
        #expect(f.store.items.isEmpty)
        #expect(try f.drops().isEmpty)
        #expect(try f.reopen().items.isEmpty)
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
    }

    @Test func invalidInputsLeaveTheShelfUnchanged() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        #expect(throws: ShelfStoreError.invalidFileURL) { try f.store.addFile(URL(string: "https://example.com")!) }
        #expect(throws: ShelfStoreError.invalidLink) { try f.store.addLink(URL(string: "relative")!) }
        #expect(throws: ShelfStoreError.invalidLink) { try f.store.addLink(f.root) }
        #expect(throws: ShelfStoreError.unsupportedImageExtension) {
            try f.store.addImage(Data([1]), fileExtension: "../txt")
        }
        #expect(throws: ShelfStoreError.unsupportedImageExtension) {
            try f.store.addImage(Data([1]), fileExtension: "exe")
        }
        #expect(f.store.items.isEmpty)
        #expect(try f.drops().isEmpty)
    }

    @Test func failedSaveRollsBackMemoryAndNewDrop() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let before = try f.store.addText("keep")
        try f.fm.removeItem(at: f.store.listURL)
        try f.fm.createDirectory(at: f.store.listURL, withIntermediateDirectories: false)
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.addText("must roll back") }
        #expect(f.store.items == [before])
        #expect(try f.drops() == [try #require(before.storedFileName)])
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.clear() }
        #expect(f.store.items == [before])
        #expect(f.fm.fileExists(atPath: try #require(f.store.url(for: before)).path))
    }

    @Test func unsafeSavedDropPathRecoversWithoutDeletingOutsideFiles() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        try f.store.addText("safe")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.store.listURL)) as? [[String: Any]])
        json[0]["storedFileName"] = "../../source.txt"
        try JSONSerialization.data(withJSONObject: json).write(to: f.store.listURL)
        let recovered = try f.reopen()
        #expect(recovered.items.isEmpty)
        #expect(recovered.recoveredCorruptFileURL != nil)
        try recovered.clear()
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
    }

    @Test func substitutedDropDirectoryCannotDeleteOutsideFiles() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("owned")
        let originalDrops = f.root.appendingPathComponent("original-drops")
        try f.fm.moveItem(at: f.store.dropsDirectory, to: originalDrops)
        let outside = f.root.appendingPathComponent("outside")
        try f.fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let victim = outside.appendingPathComponent(try #require(text.storedFileName))
        try Data("user file".utf8).write(to: victim)
        try f.fm.createSymbolicLink(at: f.store.dropsDirectory, withDestinationURL: outside)
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.clear() }
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.addText("new") }
        #expect(try Data(contentsOf: victim) == Data("user file".utf8))
        #expect(f.store.items == [text])
    }

    @Test func clearTriesEveryDropAndReportsTheFirstFailure() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let blocked = try f.store.addText("blocked")
        let other = try f.store.addText("other")
        let blockedDrop = try #require(f.store.url(for: blocked))
        let otherDrop = try #require(f.store.url(for: other))
        try f.fm.removeItem(at: blockedDrop)
        try f.fm.createDirectory(at: blockedDrop, withIntermediateDirectories: false)
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.clear() }
        #expect(f.store.items.isEmpty)
        #expect(!f.fm.fileExists(atPath: otherDrop.path))
        // The substituted directory is never deleted.
        #expect(f.fm.fileExists(atPath: blockedDrop.path))
    }

    @Test func removeTriesEveryDropAndReportsTheFirstFailure() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let blocked = try f.store.addText("blocked")
        let other = try f.store.addText("other")
        let blockedDrop = try #require(f.store.url(for: blocked))
        let otherDrop = try #require(f.store.url(for: other))
        try f.fm.removeItem(at: blockedDrop)
        try f.fm.createDirectory(at: blockedDrop, withIntermediateDirectories: false)
        #expect(throws: ShelfStoreError.unsafeStorage) { try f.store.remove(ids: [blocked.id, other.id]) }
        #expect(f.store.items.isEmpty)
        #expect(!f.fm.fileExists(atPath: otherDrop.path))
    }

    @Test func clearDeletesDropsLeftByARecoveredListButNothingElse() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let orphan = try #require(f.store.url(for: f.store.addText("left behind")))
        try Data("{broken-json".utf8).write(to: f.store.listURL)
        let recovered = try f.reopen()
        #expect(recovered.items.isEmpty)
        #expect(f.fm.fileExists(atPath: orphan.path))
        let foreign = recovered.dropsDirectory.appendingPathComponent("notes.txt")
        try Data("not the store's".utf8).write(to: foreign)
        let folder = recovered.dropsDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try f.fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = recovered.dropsDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try f.fm.createSymbolicLink(at: link, withDestinationURL: source)
        let kept = try recovered.addText("kept until cleared")
        try recovered.clear()
        #expect(!f.fm.fileExists(atPath: orphan.path))
        #expect(!f.fm.fileExists(atPath: recovered.dropsDirectory.appendingPathComponent(try #require(kept.storedFileName)).path))
        #expect(f.fm.fileExists(atPath: foreign.path))
        #expect(f.fm.fileExists(atPath: folder.path))
        #expect((try? f.fm.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
        #expect(Set(try f.drops()) == [foreign.lastPathComponent, folder.lastPathComponent])
    }

    @Test func unreadableListIsNotSetAsideAsDamaged() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let text = try f.store.addText("still here")
        try f.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.store.listURL.path)
        #expect(throws: (any Error).self) { try f.reopen() }
        try f.fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.store.listURL.path)
        #expect(!(try f.fm.contentsOfDirectory(atPath: f.store.baseDirectory.path)).contains { $0.hasPrefix("shelf.json.bad-") })
        let reopened = try f.reopen()
        #expect(reopened.items == [text])
        #expect(reopened.recoveredCorruptFileURL == nil)
    }

    #if os(macOS)
    @Test func currentFileURLFollowsARenameBeforeAnyRefresh() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let file = try f.store.addFile(source)
        let renamed = f.root.appendingPathComponent("renamed while showing.txt")
        try f.fm.moveItem(at: source, to: renamed)
        // The saved path is stale until the next refresh; a drag asks for where the file is now.
        #expect(f.store.items[0].path == source.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(ShelfStore.currentFileURL(f.store.items[0]) == renamed.resolvingSymlinksInPath().standardizedFileURL)
        try f.fm.removeItem(at: renamed)
        #expect(ShelfStore.currentFileURL(file) == nil)
        #expect(ShelfStore.currentFileURL(try f.store.addLink(URL(string: "https://example.com")!)) == nil)
    }
    #endif

    @Test func removingDropSymlinkDoesNotDeleteItsTarget() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = try f.source()
        let text = try f.store.addText("owned")
        let drop = try #require(f.store.url(for: text))
        try f.fm.removeItem(at: drop)
        try f.fm.createSymbolicLink(at: drop, withDestinationURL: source)
        try f.store.remove(id: text.id)
        #expect(try f.drops().isEmpty)
        #expect(try Data(contentsOf: source) == Data("original user file".utf8))
    }
}

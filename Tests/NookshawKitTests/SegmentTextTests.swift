import Foundation
import Testing
@testable import NookshawKit

/// The AI actions' read of the index: a hit's passage by segment id, and a whole file's text in reading order.
@Suite struct SegmentTextTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func ids(_ store: IndexStore, _ file: Int64) throws -> [Int64] {
        var ids: [Int64] = []
        try store.db.query("SELECT id FROM segments WHERE file = ? AND kind != 'name' ORDER BY id", [.int(file)]) { ids.append($0.int(0)) }
        return ids
    }

    /// A small index: a three-page PDF written out of order, a screenshot with OCR text and its picture, a note.
    func fixture() throws -> (store: IndexStore, pdf: Int64, shot: Int64) {
        let store = try IndexStore(directory: folder)
        let pdf = try store.insert(Candidate(path: "/docs/lease.pdf", kind: .pdf, size: 10, mtime: 1, inode: 1,
                                             device: 1))
        try store.addSegment(file: pdf, kind: .page, modality: .text, loc: 3, text: "Page three: pets are not allowed.")
        try store.addSegment(file: pdf, kind: .page, modality: .text, loc: 1, text: "Page one: the lease of flat 4.")
        try store.addSegment(file: pdf, kind: .page, modality: .text, loc: 2, text: "Page two: ends 31 March 2027.")
        let shot = try store.insert(Candidate(path: "/shots/error.png", kind: .screenshot, size: 10, mtime: 1,
                                              inode: 2, device: 1))
        try store.addSegment(file: shot, kind: .image, modality: .image, vector: [Float](repeating: 0.1, count: 768))
        try store.addSegment(file: shot, kind: .ocr, modality: .none, text: "Payment declined")
        let note = try store.insert(Candidate(path: "/docs/note.txt", kind: .doc, size: 10, mtime: 1, inode: 3,
                                              device: 1))
        try store.addSegment(file: note, kind: .chunk, modality: .text, loc: 1, text: "ইলিশ মাছ, written as it is")
        return (store, pdf, shot)
    }

    @Test func aFilesTextComesInPageOrder() throws {
        let (store, _, _) = try fixture()
        let pages = try store.segmentTexts(ofFile: "/docs/lease.pdf")
        #expect(pages.map(\.loc) == [1, 2, 3])
        #expect(pages.map(\.text) == ["Page one: the lease of flat 4.", "Page two: ends 31 March 2027.",
                                      "Page three: pets are not allowed."])
        #expect(pages.allSatisfy { $0.kind == .page && $0.path == "/docs/lease.pdf" })
        #expect(pages[1].piece == TextPiece("Page two: ends 31 March 2027.", loc: 2))
        #expect(try store.segmentTexts(ofFile: "/docs/missing.pdf").isEmpty)
    }

    @Test func aPictureHasOnlyItsOCRText() throws {
        let (store, _, _) = try fixture()
        let texts = try store.segmentTexts(ofFile: "/shots/error.png")
        #expect(texts.map(\.text) == ["Payment declined"])   // not the picture, not the file name
        #expect(texts.first?.kind == .ocr)
    }

    @Test func oneSegmentById() throws {
        let (store, pdf, shot) = try fixture()
        let pageIDs = try ids(store, pdf)
        let page = try #require(try store.segmentText(id: pageIDs[0]))
        #expect(page.loc == 3)
        #expect(page.file == pdf)
        #expect(page.text == "Page three: pets are not allowed.")
        let picture = try ids(store, shot)[0]
        #expect(try store.segmentText(id: picture) == nil)   // a picture has no text
        #expect(try store.segmentText(id: 9999) == nil)
        // The text as it's written, not the normalized words keyword search matches on.
        let note = try #require(try store.segmentTexts(ofFile: "/docs/note.txt").first)
        #expect(note.text == "ইলিশ মাছ, written as it is")
        #expect(try store.segmentTexts(ids: [pageIDs[2], 9999, pageIDs[1]]).map(\.loc) == [2, 1])
    }

    @Test func fileNamesAreLeftOut() throws {
        let (store, pdf, _) = try fixture()
        var nameRows: [Int64] = []
        try store.db.query("SELECT id FROM segments WHERE file = ? AND kind = 'name'", [.int(pdf)]) {
            nameRows.append($0.int(0))
        }
        for id in nameRows { #expect(try store.segmentText(id: id) == nil) }
    }
}

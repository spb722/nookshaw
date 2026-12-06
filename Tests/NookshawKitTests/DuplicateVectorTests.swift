import Foundation
import Testing
@testable import NookshawKit

@Suite struct DuplicateVectorTests {
    func vector(_ cosine: Float = 1) -> [Float] {
        var result = [Float](repeating: 0, count: Vectors.dimension)
        result[0] = cosine; result[1] = sqrt(1 - cosine * cosine)
        return result
    }

    @Test(arguments: [Float(0.97), 0.94, 0.95]) func thresholdEdges(cosine: Float) throws {
        let fixture = try DuplicateFixture()
        try fixture.add("a", bytes: Data([1]), vector: vector())
        try fixture.add("b", bytes: Data([2, 3]), vector: vector(cosine))
        let report = try fixture.scan()
        #expect(report.groups.count == (cosine >= 0.95 ? 1 : 0))
        #expect(report.groups.allSatisfy { $0.kind == .lookAlike && $0.defaultSelectedIDs.isEmpty })
    }

    @Test func exactStoredThresholdIsInclusive() throws {
        let fixture = try DuplicateFixture()
        // Binary-exact components, normalized in exactly the same way as the stored vectors.
        var b = [Float](repeating: 0, count: Vectors.dimension)
        b[0] = 1; b[1] = 0.25
        let threshold: Float = 1 / sqrt(1.0625)
        try fixture.add("a", bytes: Data([1]), vector: vector())
        try fixture.add("b", bytes: Data([2, 3]), vector: b)
        #expect(try fixture.scan(threshold: threshold).groups.count == 1)
    }

    @Test func missingMultipleAndInvalidVectorsCounted() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("missing", bytes: Data([1]), kind: .image)
        let multiple = try fixture.add("multiple", bytes: Data([2, 3]), kind: .doc, vector: vector(), modality: .text)
        try fixture.store.addSegment(file: multiple, kind: .chunk, modality: .text, vector: vector())
        try fixture.add("one", bytes: Data([4, 5, 6]), kind: .doc, vector: vector(), modality: .text)
        try fixture.add("two", bytes: Data([7, 8, 9, 10]), kind: .doc, vector: vector(), modality: .text)
        try fixture.add("bad", bytes: Data([1, 2, 3, 4, 5]), kind: .doc, vector: [0], modality: .text)
        let report = try fixture.scan()
        #expect(report.skipped.withoutVector == 1)
        #expect(report.skipped.multipleVectors == 1)
        #expect(report.skipped.invalidVectors == 1)
        #expect(report.groups.count == 1)
        #expect(report.groups[0].members.count == 2)
    }

    @Test func chainDoesNotMergeEndpoints() throws {
        let fixture = try DuplicateFixture()
        let a = try fixture.add("a", bytes: Data([1]), vector: vector())
        try fixture.add("b", bytes: Data([2, 3]), vector: vector(cos(0.2)))
        let c = try fixture.add("c", bytes: Data([4, 5, 6]), vector: vector(cos(0.4)))
        let report = try fixture.scan()
        #expect(report.groups.count == 1)
        #expect(report.groups[0].members.count == 2)
        #expect(!report.groups.contains { Set($0.members.map(\.id)).isSuperset(of: [a, c]) })
    }

    @Test func kindsModalitiesAndExactGroupsStaySeparate() throws {
        let fixture = try DuplicateFixture()
        try fixture.add("photo", bytes: Data([1]), vector: vector())
        try fixture.add("shot", bytes: Data([2, 3]), kind: .screenshot, vector: vector())
        try fixture.add("doc-text", bytes: Data([4, 5, 6]), kind: .doc, vector: vector(), modality: .text)
        try fixture.add("doc-image", bytes: Data([7, 8, 9, 10]), kind: .doc, vector: vector(), modality: .image)
        #expect(try fixture.scan().groups.isEmpty)
        let fixture2 = try DuplicateFixture()
        try fixture2.add("exact-a", vector: vector()); try fixture2.add("exact-b", vector: vector())
        let report = try fixture2.scan()
        #expect(report.groups.count == 1)
        #expect(report.groups[0].kind == .exact)
    }

    @Test func neighborCapBoundsPathologicalMatches() throws {
        let fixture = try DuplicateFixture()
        var rows: [DuplicateVectorCandidate] = []
        try fixture.store.db.transaction {
            for i in 0..<250 {
                let id = try fixture.store.insert(.init(path: "/synthetic/\(i)", kind: .image, size: 1, mtime: 0, inode: UInt64(i), device: 1))
                try fixture.store.addSegment(file: id, kind: .image, modality: .image, vector: vector())
                rows.append(.init(fileID: id, segmentID: fixture.store.db.lastInsertID))
            }
        }
        let snapshot = try DuplicateIndexSnapshot(file: fixture.store.file)
        let scored = try DuplicateVectorScoring.score(rows: rows, snapshot: snapshot, threshold: 0.95, exactMembership: [:], checkpoint: {})
        var counts: [Int64: Int] = [:]
        for pair in scored.pairs { counts[pair.a, default: 0] += 1; counts[pair.b, default: 0] += 1 }
        #expect(scored.truncated)
        #expect(counts.values.max() == 200)
        #expect(scored.peakBytes < DuplicateScanner.bufferLimitBytes)
    }

    @Test func twentyThousandVectorsUseFixedBuffers() throws {
        let fixture = try DuplicateFixture()
        try fixture.store.db.transaction {
            for i in 0..<20_000 {
                try fixture.add("v\(i)", bytes: Data([1]), vector: FakeEmbedder.vector(for: "duplicate-memory-\(i)"), sparseSize: i + 1)
            }
        }
        var opens = 0
        let report = try fixture.scan(access: .init(open: { opens += 1; return try FileHandle(forReadingFrom: $0) }))
        #expect(report.candidateCount == 20_000)
        #expect(opens == 0)
        #expect(report.peakBufferBytes > 0)
        #expect(report.peakBufferBytes < DuplicateScanner.bufferLimitBytes)
        #expect(!report.cancelled)
        print("Duplicate 20k test: peak numeric work buffers = \(report.peakBufferBytes) bytes; limit = \(DuplicateScanner.bufferLimitBytes)")
    }
}

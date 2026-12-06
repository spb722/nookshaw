import Testing
@testable import NookshawKit

@Suite struct ShelfCountsTests {
    @Test func missingFilesStayInHeaderOnly() {
        let counts = ShelfCounts(total: 6, missing: 1)
        #expect(counts.header == "Shelf · 6")
        #expect(counts.headerCount == 6)
        #expect(counts.dragOutCount == 5)
        #expect(counts.dragOutTitle == "Drag All 5 Out")
    }

    @Test func emptyAllMissingAndAllAvailable() {
        #expect(ShelfCounts(total: 0, missing: 0).header == "Shelf · 0")
        #expect(ShelfCounts(total: 0, missing: 0).dragOutCount == 0)
        #expect(ShelfCounts(total: 4, missing: 4).dragOutCount == 0)
        #expect(ShelfCounts(total: 4, missing: 0).dragOutCount == 4)
    }

    @Test func countsStayWithinTheShelfTotal() {
        #expect(ShelfCounts(total: 2, missing: 3).dragOutCount == 0)
        #expect(ShelfCounts(total: 2, missing: -1).dragOutCount == 2)
        #expect(ShelfCounts(total: -1, missing: 0).headerCount == 0)
    }
}

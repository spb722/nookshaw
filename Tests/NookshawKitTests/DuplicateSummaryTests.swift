import Foundation
import Testing
@testable import NookshawKit

@Suite struct DuplicateSummaryTests {
    private func summary(ticked: Int, bytes: Int64, exactGroups: Int, lookAlikeGroups: Int) -> String {
        DuplicateSummary.text(ticked: ticked, bytes: bytes, exactGroups: exactGroups,
                              lookAlikeGroups: lookAlikeGroups) { "\($0 / 1_000) KB" }
    }

    @Test func mixedGroupsAndTickedBytes() {
        #expect(summary(ticked: 2, bytes: 126_000, exactGroups: 1, lookAlikeGroups: 1)
                == "2 ticked · frees 126 KB · 1 set of copies, 1 set of look-alikes")
    }

    @Test func groupPluralsAndAbsentKinds() {
        #expect(summary(ticked: 1, bytes: 63_000, exactGroups: 2, lookAlikeGroups: 0)
                == "1 ticked · frees 63 KB · 2 sets of copies")
        #expect(summary(ticked: 1, bytes: 63_000, exactGroups: 0, lookAlikeGroups: 2)
                == "1 ticked · frees 63 KB · 2 sets of look-alikes")
    }

    @Test func nothingTickedAndNoGroups() {
        #expect(summary(ticked: 0, bytes: 0, exactGroups: 0, lookAlikeGroups: 0)
                == "0 ticked · frees 0 KB")
        #expect(summary(ticked: 0, bytes: 0, exactGroups: 1, lookAlikeGroups: 0)
                == "0 ticked · frees 0 KB · 1 set of copies")
    }

    @Test func defaultFormatterUsesNumericZeroInTheCurrentLocale() {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        #expect(DuplicateSummary.text(ticked: 0, bytes: 0, exactGroups: 0, lookAlikeGroups: 0)
                == "0 ticked · frees " + formatter.string(fromByteCount: 0))
    }

    @Test func byteFormatterReceivesTheUnroundedTotal() {
        var received: Int64?
        let result = DuplicateSummary.text(ticked: 2, bytes: 126_123, exactGroups: 0, lookAlikeGroups: 0) {
            received = $0
            return "formatted bytes"
        }
        #expect(received == 126_123)
        #expect(result == "2 ticked · frees formatted bytes")
    }
}

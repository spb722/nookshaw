import Foundation
import Testing
@testable import NookshawKit

@Suite struct ClipPrivacyTests {
    @Test(arguments: Array(ClipPrivacy.excludedTypes))
    func markersRejectBeforeAnyPayloadRead(_ marker: String) {
        let board = FakePasteboard([ClipType.text: "secret"], markers: [marker])
        #expect(board.recordableContent() == nil)
        #expect(board.reads == 0)
    }

    @Test(arguments: Array(ClipPrivacy.defaultExcludedBundleIDs))
    func defaultPasswordManagersAreExcluded(_ bundle: String) {
        let board = FakePasteboard([ClipType.text: "secret"])
        #expect(board.recordableContent(source: bundle) == nil)
        #expect(board.reads == 0)
    }

    @Test func excludedAppsCanBeAddedAndRemovedButMarkersAlwaysWin() {
        let board = FakePasteboard([ClipType.text: "normal"])
        #expect(board.recordableContent(source: "org.editor", excluded: ["org.editor"]) == nil)
        #expect(board.recordableContent(source: "com.1password.1password", excluded: []) == .text("normal"))
        #expect(!ClipPrivacy.shouldRecord(types: ["org.nspasteboard.ConcealedType"], sourceBundleID: nil, excluded: []))
    }

    @Test func ordinaryAndUnknownSourcesAreRecorded() {
        let board = FakePasteboard([ClipType.text: "normal"])
        #expect(board.recordableContent(source: "com.apple.TextEdit") == .text("normal"))
        #expect(board.recordableContent() == .text("normal"))
        #expect(board.reads == 2)
    }
}

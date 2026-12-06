import Foundation
import Testing
@testable import NookshawKit

@Suite struct CountdownTextTests {
    private func layout(_ title: String, time: String = "5 min", width: Double) -> String {
        CountdownText.layout(title: title, time: time, maxWidth: width) { Double($0.count) }
    }

    @Test func shortLayout() {
        #expect(layout("Standup", width: 15) == "Standup · 5 min")
        #expect(layout("  Daily\n Standup ", width: 30) == "Daily Standup · 5 min")
        #expect(layout(" \n ", width: 15) == "Meeting · 5 min")
        #expect(layout("", width: 15) == "Meeting · 5 min")
        #expect(layout("", width: 10) == "M… · 5 min")
    }

    @Test func longLayoutTruncatesOnlyTitle() {
        #expect(layout("Quarterly planning with the whole team", width: 20) == "Quarterly p… · 5 min")
        #expect(layout("Quarterly planning", width: 19) == "Quarterly… · 5 min")
        #expect(layout("Standup", width: 9) == "… · 5 min")
        #expect(layout("🧑🏽‍💻🧑🏽‍💻🧑🏽‍💻", width: 10) == "🧑🏽‍💻… · 5 min")
    }

    @Test func longTitlesNeedLogarithmicMeasurements() {
        var measurements = 0
        let result = CountdownText.layout(title: String(repeating: "A", count: 2_000), time: "5 min", maxWidth: 20) {
            measurements += 1
            return Double($0.count)
        }
        #expect(result == String(repeating: "A", count: 11) + "… · 5 min")
        #expect(measurements <= 15)
    }

    @Test func timeOnlyFits() {
        #expect(layout("Standup", width: 5) == "5 min")
        #expect(layout("Standup", width: 8) == "5 min")
    }

    @Test func nothingFits() {
        #expect(layout("Standup", width: 4) == "")
        #expect(layout("Standup", width: 0) == "")
        #expect(layout("Standup", width: -1) == "")
        #expect(layout("Standup", width: .nan) == "")
    }

    @Test func injectedMeasurementReservesTheActualTimeWidth() {
        let result = CountdownText.layout(title: "WWWW", time: "5 min", maxWidth: 14) { text in
            text.reduce(0) { $0 + ($1 == "W" ? 4 : 1) }
        }
        #expect(result == "W… · 5 min")
    }

    @Test func countdownAndStartBoundary() {
        let now = Date(timeIntervalSince1970: 1000)
        #expect(CountdownText.make(title: "Standup", start: now.addingTimeInterval(300), now: now) == "Standup in 5 min")
        #expect(CountdownText.make(title: "Standup", start: now.addingTimeInterval(301), now: now) == "Standup in 6 min")
        #expect(CountdownText.make(title: "Standup", start: now.addingTimeInterval(1), now: now) == "Standup in 1 min")
        #expect(CountdownText.make(title: "Standup", start: now, now: now) == nil)
        #expect(CountdownText.make(title: "Standup", start: now.addingTimeInterval(-1), now: now) == nil)
    }

    @Test func truncationWhitespaceAndUnicode() {
        let now = Date(timeIntervalSince1970: 1000)
        let start = now.addingTimeInterval(300)
        #expect(CountdownText.make(title: "A very long meeting title about quarterly planning", start: start, now: now) == "A very long meeting… in 5 min")
        #expect(CountdownText.make(title: " Daily\n  Standup ", start: start, now: now) == "Daily Standup in 5 min")
        #expect(CountdownText.make(title: "  ", start: start, now: now) == "Meeting in 5 min")
        let emoji = String(repeating: "🧑🏽‍💻", count: 21)
        #expect(CountdownText.make(title: emoji, start: start, now: now) == String(repeating: "🧑🏽‍💻", count: 19) + "… in 5 min")
    }
}

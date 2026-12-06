import Foundation
import Testing
@testable import NookshawKit

@Suite struct CalendarEventFixtureTests {
    @Test func fixtureRoundTrip() throws {
        let json = #"""
        [{"id":"weekly","title":"Budget review","start":"2026-10-20T10:00:00.125Z",
          "end":"2026-10-20T11:00:00.125Z","isAllDay":false,"calendarID":"work",
          "isCancelled":false,"myStatus":"tentative","url":"https://zoom.us/j/123?pwd=abc",
          "location":"Room 1","notes":"Review draft","attendeeNames":["Dana Lee"]},
         {"id":"weekly","title":"Budget review","start":"2026-10-27T10:00:00Z",
          "end":"2026-10-27T11:00:00Z","isAllDay":false,"calendarID":"work",
          "isCancelled":false,"myStatus":"pending","attendeeNames":[]}]
        """#
        let decoded = try CalendarEventFixtures.decode(Data(json.utf8))
        #expect(decoded.count == 2)
        #expect(decoded[0].meetingLink?.zoomPassword == "abc")
        #expect(decoded[0].attendeeNames == ["Dana Lee"])
        #expect(decoded[0].occurrenceID != decoded[1].occurrenceID)
        #expect(decoded[0].occurrenceID.hasPrefix("weekly|"))
        #expect(try CalendarEventFixtures.decode(CalendarEventFixtures.encode(decoded)) == decoded)
    }

    @Test func ownIdentityExcludedAndOccurrenceStable() {
        let start = Date(timeIntervalSince1970: 1000)
        let event = CalendarEvent(id: "id", title: "Title", start: start, end: start.addingTimeInterval(60), calendarID: "work",
                                  attendeeNames: ["User Name", "Dana Lee", "USER@EXAMPLE.COM"], ownIdentities: ["user name", "user@example.com"])
        #expect(event.attendeeNames == ["Dana Lee"])
        #expect(event.occurrenceID == "id|1000")
        let renamed = CalendarEvent(id: "id", title: "New title", start: start, end: start.addingTimeInterval(60), calendarID: "work")
        #expect(renamed.occurrenceID == event.occurrenceID)
    }
}

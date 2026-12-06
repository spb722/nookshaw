import Foundation
import Testing
@testable import NookshawKit

/// The app's debug fixtures (scripts/testbed/meetings, for -debugMeetings) decode, and give what the debug runs are
/// checked against: the "Next up" rows, the days, and each provider's Join link.
@Suite struct MeetingsDebugFixtureTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../scripts/testbed/meetings").standardized
    static let morning = ISO8601DateFormatter().date(from: "2026-10-20T10:10:00Z")!
    static let evening = ISO8601DateFormatter().date(from: "2026-10-20T18:00:00Z")!

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func fixture(_ name: String) throws -> [CalendarEvent] {
        try CalendarEventFixtures.decode(Data(contentsOf: Self.folder.appendingPathComponent(name + ".json")))
    }

    @Test func mainFixtureNextUpAndDays() throws {
        let events = try fixture("main")
        #expect(MeetingFilter.nextUp(events, now: Self.morning, calendar: utc).map(\.title)
                == ["Standup", "Design review", "Lunch with Alex"])
        let days = MeetingFilter.days(events, now: Self.morning, calendar: utc)
        #expect(days[0].allDay.map(\.title) == ["Public holiday"])
        #expect(days[0].timed.map(\.title) == ["Standup", "Design review", "Lunch with Alex", "1:1 with Priya",
                                               "Vendor call", "Team room", "Reading group"])
        #expect(days[1].allDay.map(\.title) == ["Offsite"])
        #expect(days[1].timed.map(\.title) == ["Planning", "Quarterly review"])
        let excluded = MeetingFilter.days(events, now: Self.morning, calendar: utc,
                                          excludedCalendarIDs: ["Google/Holidays", "iCloud/Personal"])
        #expect(excluded[0].allDay.isEmpty)
        #expect(!excluded[0].timed.contains { $0.calendarID == "iCloud/Personal" })
    }

    @Test func dayDoneShowsTomorrowsFirst() throws {
        let next = MeetingFilter.nextUp(try fixture("day-done"), now: Self.evening, calendar: utc)
        #expect(next.map(\.title) == ["Planning"])
        #expect(MeetingLabels.soon(start: next[0].start, now: Self.evening) == "in 15 h")
    }

    @Test func emptyFixtureShowsNothing() throws {
        let events = try fixture("empty")
        #expect(MeetingFilter.nextUp(events, now: Self.morning, calendar: utc).isEmpty)
        #expect(MeetingFilter.days(events, now: Self.morning, calendar: utc).allSatisfy { $0.timed.isEmpty })
    }

    @Test func providersFixtureJoinLinks() throws {
        let links = Dictionary(uniqueKeysWithValues: try fixture("providers").map { ($0.title, $0.meetingLink) })
        func open(_ title: String, app: Bool = false) -> String? {
            links[title]??.openURL(zoomAppAvailable: app).absoluteString
        }
        #expect(links["Meet"]??.provider == .meet)
        #expect(links["Meet lookup"]??.provider == .meet)
        #expect(open("Zoom with password", app: true) == "zoommtg://acme.zoom.us/join?action=join&confno=81234567890&pwd=AbC123")
        #expect(open("Zoom with password") == "https://acme.zoom.us/j/81234567890?pwd=AbC123")
        #expect(open("Zoom without password", app: true) == "zoommtg://zoom.us/join?action=join&confno=81234567890")
        #expect(links["Zoom webinar"]??.zoomMeetingID == "99887766554")
        #expect(open("Zoom gov", app: true) == "zoommtg://agency.zoomgov.com/join?action=join&confno=1612345678&pwd=Gov9")
        #expect(open("Zoom personal room", app: true) == "https://acme.zoom.us/my/dana.lee")
        for title in ["Teams meetup-join", "Teams meet", "Teams live", "Teams in a safelink"] {
            #expect(links[title]??.provider == .teams, "\(title)")
        }
        #expect(links["Teams in a safelink"]??.webURL.host == "teams.microsoft.com")
        #expect(open("Meet behind a Google redirect") == "https://meet.google.com/red-irec-tme")
        #expect(links["Webex"]??.provider == .webex)
        #expect(links["Webex meet"]??.provider == .webex)
        #expect(links["Generic in location"]??.provider == .other)
        #expect(links["Document then Zoom"]??.provider == .zoom)
        #expect(links["Teams in location, Zoom in notes"]??.provider == .teams)
        for title in ["Unknown link in notes only", "Script link", "No link"] {
            #expect(links[title]! == nil, "\(title)")
        }
    }

    @Test func soonLabels() {
        let now = Self.morning
        #expect(MeetingLabels.soon(start: now.addingTimeInterval(-600), now: now) == "Now")
        #expect(MeetingLabels.soon(start: now, now: now) == "Now")
        #expect(MeetingLabels.soon(start: now.addingTimeInterval(1), now: now) == "in 1 min")
        #expect(MeetingLabels.soon(start: now.addingTimeInterval(50 * 60), now: now) == "in 50 min")
        #expect(MeetingLabels.soon(start: now.addingTimeInterval(60 * 60), now: now) == "in 1 h")
        #expect(MeetingLabels.soon(start: now.addingTimeInterval(135 * 60 - 30), now: now) == "in 2 h 15 min")
        #expect(MeetingLabels.short("  Weekly \n sync ") == "Weekly sync")
        #expect(MeetingLabels.short("") == "Meeting")
        #expect(MeetingLabels.short(String(repeating: "a", count: 50), limit: 10) == "aaaaaaaaa…")
    }
}

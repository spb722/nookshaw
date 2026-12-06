import Foundation
import Testing
@testable import NookshawKit

@Suite struct MeetingPrepQueryTests {
    @Test func titleOnlyEmptyNotesCapAndDeduplication() {
        #expect(MeetingPrepQuery.build(title: "Q3 budget review") == "Q3 budget review")
        #expect(MeetingPrepQuery.build(title: "Q3 budget review", notes: "") == "Q3 budget review")
        #expect(MeetingPrepQuery.build(title: "Budget review", notes: "Budget review\nReview draft\nReview   draft") == "Budget review Review draft")
        let text = MeetingPrepQuery.build(title: "Budget review", notes: String(repeating: "Agenda discussion ", count: 50))
        #expect(text?.count == 300)
        #expect(text?.hasPrefix("Budget review ") == true)
        #expect(MeetingPrepQuery.build(title: String(repeating: "🧑🏽‍💻Budget ", count: 100))?.count == 300)
    }

    @Test(arguments: [
        """
        Join Zoom Meeting
        https://acme.zoom.us/j/81234567890?pwd=secret
        Meeting ID: 812 3456 7890
        Passcode: AbC123
        One tap mobile
        +16699006833,,81234567890#,,,,*123456# US (San Jose)
        Dial by your location
        +1 669 900 6833 US
        Find your local number: https://zoom.us/u/abc
        Review Q3 budget draft
        """,
        """
        Join with Google Meet
        Video call link: https://meet.google.com/abc-defg-hij
        Join by phone
        (US) +1 234-567-8901 PIN: 123 456 789#
        More phone numbers: https://tel.meet/abc-defg-hij?pin=123
        Review Q3 budget draft
        """,
        """
        Microsoft Teams meeting
        Join the meeting now
        https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc/0
        Meeting ID: 123 456 789
        Passcode: AbC123
        Need help? https://aka.ms/JoinTeamsMeeting
        Dial in by phone
        +1 234-567-8901,,123456789#
        Phone conference ID: 123 456 789#
        For organizers: Meeting options | Reset dial-in PIN
        Review Q3 budget draft
        """,
        """
        Join Webex Meeting
        Join from the meeting link
        https://acme.webex.com/acme/j.php?MTID=abc
        Meeting number (access code): 1234 567 890
        Meeting password: AbC123
        Join by phone
        +1-650-479-3208 United States Toll
        Join from a video system
        Dial 123456789@acme.webex.com
        You can also dial 173.243.2.68 and enter your meeting number.
        Review Q3 budget draft
        """
    ]) func realisticInvite(body: String) {
        let query = MeetingPrepQuery.build(title: "Budget review", notes: body)
        #expect(query == "Budget review Review Q3 budget draft")
    }

    @Test func stripInlineLinksEmailsPhonesAndHTML() {
        let notes = """
        Draft at https://example.com/doc and example.org/agenda
        Contact dana@example.com tel:+12345678901
        <p>Review roadmap</p><br>Review roadmap
        """
        let query = MeetingPrepQuery.build(title: "Launch", notes: notes)
        #expect(query == "Launch Draft at and Contact Review roadmap")
        #expect(MeetingPrepQuery.build(title: "Plan", notes: "Use custom:secret and file:///tmp/nope") == "Plan Use and")
        #expect(MeetingPrepQuery.build(title: "Plan", notes: "Call Dana on +1 234 567 8901 about the budget") == "Plan Call Dana on about the budget")
    }

    @Test(arguments: ["Password manager rollout", "Microsoft Teams migration review", "Need help with budget",
                      "Meeting ID cleanup", "Dial plan for support", "Q3 2026 OKR"])
    func titleIsKeptEvenWhenItLooksLikeBoilerplate(title: String) {
        #expect(MeetingPrepQuery.build(title: title) == title)
        #expect(MeetingPrepQuery.build(title: title, notes: "Join Zoom Meeting\nMeeting ID: 812 3456 7890") == title)
        #expect(MeetingPrepQuery.build(title: title + " https://zoom.us/j/123 +1 650 479 3208") == title)
    }

    @Test func datesAndIDsInNotesStay() {
        #expect(MeetingPrepQuery.build(title: "Launch", notes: "Ship by 2026-10-20 and review INV 123456789")
                == "Launch Ship by 2026-10-20 and review INV 123456789")
        #expect(MeetingPrepQuery.build(title: "Launch", notes: "2026-10-20 release checklist") == "Launch 2026-10-20 release checklist")
        #expect(MeetingPrepQuery.build(title: "Launch", notes: "Call 650-479-3208 about the release") == "Launch Call about the release")
        #expect(MeetingPrepQuery.build(title: "Launch", notes: "650-479-3208 United States Toll\nRelease notes") == "Launch Release notes")
    }

    @Test func attendeeOptionOwnIdentitiesAndNothingMeaningful() {
        let attendees = ["Dana Lee", "Own Name", "Own Name <own@example.com>", "OWN@EXAMPLE.COM", "Dana Lee"]
        #expect(MeetingPrepQuery.build(title: "Budget", attendees: attendees) == "Budget")
        #expect(MeetingPrepQuery.build(title: "Budget", attendees: attendees, includeAttendees: true,
                                       ownIdentities: ["own name", "own@example.com"]) == "Budget Dana Lee")
        for generic in ["Meeting", "Call", "Sync", "the and with", ""] {
            #expect(MeetingPrepQuery.build(title: generic, notes: "Join Zoom Meeting\nMeeting ID: 123456\nhttps://zoom.us/j/123") == nil)
        }
        #expect(MeetingPrepQuery.build(title: "Sync", notes: "Budget decisions") == "Sync Budget decisions")
        #expect(MeetingPrepQuery.build(title: "会议预算") == "会议预算")
    }
}

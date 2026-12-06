import Foundation
import Testing
@testable import NookshawKit

@Suite struct MeetingLinkTests {
    @Test(arguments: [
        ("https://meet.google.com/abc-defg-hij", MeetingLink.Provider.meet),
        ("https://meet.google.com/lookup/project", .meet),
        ("https://zoom.us/j/81234567890", .zoom),
        ("https://acme.zoom.us/j/81234567890?pwd=AbC123", .zoom),
        ("https://zoom.us/w/123456789", .zoom),
        ("https://zoom.us/s/123456789", .zoom),
        ("https://zoom.us/my/team", .zoom),
        ("https://acme.zoom.us/J/81234567890", .zoom),
        ("https://zoomgov.com/j/123456789", .zoom),
        ("https://acme.zoomgov.com/j/123456789", .zoom),
        ("https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc/0?context=test", .teams),
        ("https://teams.microsoft.com/meet/12345", .teams),
        ("https://teams.live.com/meet/12345", .teams),
        ("https://acme.webex.com/acme/j.php?MTID=abc", .webex),
        ("https://acme.webex.com/meet/team", .webex),
        ("https://acme.webex.com/join/team", .webex),
        ("https://acme.webex.com/wbxmjs/joinservice/abc", .webex),
        ("https://ACME.ZOOM.US/j/12345", .zoom)
    ]) func providers(fixture: (String, MeetingLink.Provider)) {
        #expect(MeetingLinks.detect(notes: fixture.0)?.provider == fixture.1)
    }

    @Test func extractionAndWrappers() throws {
        let link = "https://acme.zoom.us/j/123456789?pwd=A%26B%2BC"
        let wrappers = [link, "<\(link)>", "<a href=\"\(link)\">Join</a>", "Join (\(link)).,;",
                        wrap(link, host: "nam01.safelinks.protection.outlook.com", key: "url"),
                        wrap(link, host: "www.google.com", key: "q"),
                        link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!]
        for text in wrappers {
            let found = try #require(MeetingLinks.detect(notes: text))
            #expect(found.provider == .zoom)
            #expect(found.zoomMeetingID == "123456789")
            #expect(found.zoomPassword == "A&B+C")
        }
        let html = "<a href=\"https://zoom.us/j/123?x=1&amp;pwd=secret\">Join</a>"
        #expect(MeetingLinks.detect(notes: html)?.zoomPassword == "secret")
        let teams = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_xyz/0?context=%7B%22Tid%22%3A%22abc%22%7D"
        #expect(MeetingLinks.detect(notes: wrap(teams, host: "eur.safelinks.protection.outlook.com", key: "url"))?.webURL.absoluteString == teams)
        var nested = teams
        for _ in 0..<3 { nested = wrap(nested, host: "www.google.com", key: "q") }
        #expect(MeetingLinks.detect(notes: nested)?.provider == .teams)
        #expect(MeetingLinks.detect(notes: wrap(nested, host: "www.google.com", key: "q")) == nil)
    }

    @Test func precedenceAndFallback() {
        let zoom = "https://zoom.us/j/123"
        let teams = "https://teams.live.com/meet/123"
        #expect(MeetingLinks.detect(url: URL(string: "https://docs.example.com/agenda"), notes: zoom)?.provider == .zoom)
        #expect(MeetingLinks.detect(location: teams, notes: zoom)?.provider == .teams)
        #expect(MeetingLinks.detect(url: URL(string: zoom), location: teams)?.provider == .zoom)
        #expect(MeetingLinks.detect(notes: "\(teams) \(zoom)")?.provider == .teams)
        #expect(MeetingLinks.detect(notes: "https://example.com/agenda") == nil)
        #expect(MeetingLinks.detect(location: "https://whereby.com/team-room")?.provider == .other)
        #expect(MeetingLinks.detect(url: URL(string: "https://first.example/a"), location: "https://second.example/b")?.webURL.host == "first.example")
        #expect(MeetingLinks.detect(location: "http://unknown.example/room") == nil)
        #expect(MeetingLinks.detect(notes: "http://zoom.us/j/123")?.provider == .zoom)
    }

    @Test func zoomAppLinksAndSafety() throws {
        let link = try #require(MeetingLinks.detect(location: "https://acme.zoom.us/j/123?pwd=A%26B%2BC"))
        let app = try #require(link.zoomAppURL)
        #expect(app.scheme == "zoommtg")
        #expect(app.host == "acme.zoom.us")
        #expect(app.path == "/join")
        let items = URLComponents(url: app, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "pwd" }?.value == "A&B+C")
        #expect(items?.first { $0.name == "action" }?.value == "join")
        #expect(items?.first { $0.name == "confno" }?.value == "123")
        #expect(link.openURL(zoomAppAvailable: true) == app)
        #expect(link.openURL(zoomAppAvailable: false) == link.webURL)
        #expect(link.isSafeToOpen(app))
        #expect(!MeetingLinks.isSafeToOpen(app))
        #expect(!link.isSafeToOpen(URL(string: "zoommtg://evil.example/join?confno=123")!))
        let noPassword = try #require(MeetingLinks.detect(notes: "https://zoom.us/j/123"))
        #expect(noPassword.zoomPassword == nil)
        #expect(noPassword.zoomAppURL?.absoluteString == "zoommtg://zoom.us/join?action=join&confno=123")
        #expect(MeetingLinks.detect(notes: "https://zoom.us/my/team")?.zoomAppURL == nil)
        for unsafe in ["file:///tmp/meeting", "javascript:alert(1)", "zoommtg://zoom.us/join?confno=123", "https://user:pass@zoom.us/j/123"] {
            let url = try #require(URL(string: unsafe))
            #expect(!MeetingLinks.isSafeToOpen(url))
            #expect(MeetingLinks.detect(url: url) == nil)
        }
        for spoof in ["https://evilzoom.us/j/123", "https://zoom.us.evil.example/j/123", "https://meet.google.com.evil.example/abc-defg-hij"] {
            #expect(MeetingLinks.detect(notes: spoof) == nil)
        }
    }

    private func wrap(_ target: String, host: String, key: String) -> String {
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        url.path = host == "www.google.com" ? "/url" : "/"
        url.queryItems = [URLQueryItem(name: key, value: target)]
        return url.url!.absoluteString
    }
}

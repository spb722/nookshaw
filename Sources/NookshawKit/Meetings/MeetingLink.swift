import Foundation

public struct MeetingLink: Equatable, Sendable {
    public enum Provider: String, Codable, Sendable { case meet, zoom, teams, webex, other }
    public let provider: Provider
    public let webURL: URL
    public let zoomMeetingID: String?
    public let zoomPassword: String?

    // Only the detector constructs links; an invite cannot supply a trusted custom-scheme URL.
    fileprivate init(provider: Provider, webURL: URL, zoomMeetingID: String? = nil, zoomPassword: String? = nil) {
        self.provider = provider
        self.webURL = webURL
        self.zoomMeetingID = zoomMeetingID
        self.zoomPassword = zoomPassword
    }

    public var zoomAppURL: URL? {
        guard provider == .zoom, let id = zoomMeetingID, let host = webURL.host else { return nil }
        var components = URLComponents()
        components.scheme = "zoommtg"
        components.host = host
        components.path = "/join"
        components.queryItems = [URLQueryItem(name: "action", value: "join"), URLQueryItem(name: "confno", value: id)]
        if let password = zoomPassword { components.queryItems?.append(URLQueryItem(name: "pwd", value: password)) }
        return components.url
    }

    public func openURL(zoomAppAvailable: Bool) -> URL {
        zoomAppAvailable ? (zoomAppURL ?? webURL) : webURL
    }

    public func isSafeToOpen(_ url: URL) -> Bool {
        MeetingLinks.isSafeToOpen(url) || (zoomAppURL != nil && url == zoomAppURL)
    }
}

public enum MeetingLinks {
    public static func isSafeToOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }

    public static func detect(url: URL? = nil, location: String? = nil, notes: String? = nil) -> MeetingLink? {
        var fallback: MeetingLink?
        for (field, text) in [url?.absoluteString, location, notes].enumerated() {
            guard let text else { continue }
            for token in tokens(in: text) {
                guard let candidate = unwrap(token), isSafeToOpen(candidate) else { continue }
                if let link = recognize(candidate) { return link }
                if field < 2, fallback == nil, candidate.scheme?.lowercased() == "https" {
                    fallback = MeetingLink(provider: .other, webURL: candidate)
                }
            }
        }
        return fallback
    }

    /// Compiled once: links are detected each time a menu or a row asks for one.
    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"(?i)https?(?:://|%3a%2f%2f|%253a%252f%252f|%25253a%25252f%25252f)[^\s<>"']+"#)

    private static func tokens(in text: String) -> [String] {
        // Keep encoded URLs intact until unwrapping: decoding an entire invite can split query values.
        let regex = tokenPattern
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range, in: text) else { return nil }
            var token = String(text[range]).replacingOccurrences(of: "&amp;", with: "&")
            while let last = token.last, ").,;>\"'".contains(last) { token.removeLast() }
            return token
        }
    }

    private static func unwrap(_ token: String) -> URL? {
        var value = token
        for level in 0...3 {
            if value.lowercased().hasPrefix("http%") || value.lowercased().hasPrefix("https%") {
                guard level < 3, let decoded = value.removingPercentEncoding, decoded != value else { return nil }
                value = decoded
                continue
            }
            guard let url = URL(string: value), let host = url.host?.lowercased() else { return nil }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let key: String?
            if host == "safelinks.protection.outlook.com" || host.hasSuffix(".safelinks.protection.outlook.com") {
                key = "url"
            } else if ["www.google.com", "google.com"].contains(host), url.path == "/url" {
                key = "q"
            } else { return url }
            guard level < 3, let inner = components?.queryItems?.first(where: { $0.name == key })?.value,
                  inner != value else { return nil }
            value = inner
        }
        return nil
    }

    private static func recognize(_ url: URL) -> MeetingLink? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path
        func matches(_ pattern: String) -> Bool { path.range(of: pattern, options: .regularExpression) != nil }
        if host == "meet.google.com", matches(#"^/(?:[a-zA-Z]{3}-[a-zA-Z]{4}-[a-zA-Z]{3}(?:/|$)|lookup/[^/]+)"#) {
            return MeetingLink(provider: .meet, webURL: url)
        }
        if ["zoom.us", "zoomgov.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            let parts = path.split(separator: "/")
            if parts.count == 2, ["j", "w", "s"].contains(parts[0].lowercased()),
               !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) {
                let password = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pwd" }?.value
                return MeetingLink(provider: .zoom, webURL: url, zoomMeetingID: String(parts[1]), zoomPassword: password)
            }
            if parts.count == 2, parts[0].lowercased() == "my" { return MeetingLink(provider: .zoom, webURL: url) }
        }
        if (host == "teams.microsoft.com" && matches(#"^/(?:l/meetup-join|meet)/.+"#)) ||
            (host == "teams.live.com" && matches(#"^/meet/.+"#)) {
            return MeetingLink(provider: .teams, webURL: url)
        }
        if host.hasSuffix(".webex.com"), matches(#"/(?:j\.php(?:/|$)|meet/|join/|wbxmjs/joinservice/)"#) {
            return MeetingLink(provider: .webex, webURL: url)
        }
        return nil
    }
}

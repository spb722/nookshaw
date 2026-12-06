import Foundation

/// In-memory calendar data. Codable exists for synthetic debug fixtures, not persistence of real events.
public struct CalendarEvent: Codable, Equatable, Sendable, Identifiable {
    public enum AttendanceStatus: String, Codable, Sendable, CaseIterable {
        case accepted, tentative, pending, declined, none
    }

    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let calendarID: String
    public let isCancelled: Bool
    public let myStatus: AttendanceStatus
    public let url: URL?
    public let location: String?
    public let notes: String?
    /// Display names excluding the current user. The calendar adapter must remove the current user.
    public let attendeeNames: [String]
    /// Repeating events can share an event id; their occurrence starts distinguish them.
    public var occurrenceID: String { id + "|" + String(Int(start.timeIntervalSince1970.rounded(.down))) }

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false,
                calendarID: String, isCancelled: Bool = false, myStatus: AttendanceStatus = .none,
                url: URL? = nil, location: String? = nil, notes: String? = nil,
                attendeeNames: [String] = [], ownIdentities: [String] = []) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarID = calendarID
        self.isCancelled = isCancelled
        self.myStatus = myStatus
        self.url = url
        self.location = location
        self.notes = notes
        let own = Set(ownIdentities.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        self.attendeeNames = attendeeNames.filter {
            !own.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    public var meetingLink: MeetingLink? { MeetingLinks.detect(url: url, location: location, notes: notes) }
    public var qualifiesForReminder: Bool { !isAllDay && !isCancelled && myStatus != .declined && end > start }
}

/// A JSON array of events with ISO-8601 dates. All non-optional stored fields are required.
/// occurrenceID is derived rather than serialized, so fixtures cannot carry a stale identity.
public enum CalendarEventFixtures {
    public static func decode(_ data: Data) throws -> [CalendarEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected ISO-8601 date"))
        }
        return try decoder.decode([CalendarEvent].self, from: data)
    }

    public static func encode(_ events: [CalendarEvent]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return try encoder.encode(events)
    }
}

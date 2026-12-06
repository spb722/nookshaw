import Foundation

/// The Meetings feature's settings, read and saved through `AppSettings.defaults`, so launch arguments override them
/// (`-meetingsEnabled YES`) and `-defaultsSuite` keeps test runs apart. Off by default: until it's on, Nookshaw does no
/// calendar work at all. Calendars are stored as the ones left out, so a calendar added later is shown by default.
nonisolated struct MeetingsSettings: Sendable {
    var enabled: Bool
    /// Calendar identifiers the user unchecked.
    var excludedCalendars: Set<String>

    static func load() -> MeetingsSettings {
        let defaults = AppSettings.defaults
        return MeetingsSettings(
            enabled: defaults.bool(forKey: "meetingsEnabled"),
            excludedCalendars: Set(defaults.stringArray(forKey: "meetingsExcludedCalendars") ?? []))
    }

    static func save(enabled: Bool) {
        AppSettings.defaults.set(enabled, forKey: "meetingsEnabled")
    }

    static func save(excludedCalendars: Set<String>) {
        AppSettings.defaults.set(excludedCalendars.sorted(), forKey: "meetingsExcludedCalendars")
    }
}

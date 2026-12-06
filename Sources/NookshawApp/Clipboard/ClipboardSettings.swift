import NookshawKit
import Foundation

/// Clipboard history's settings, read and saved through `AppSettings.defaults`, so launch arguments override them
/// (`-clipboardPaused YES`) and `-defaultsSuite` keeps test runs apart. The hotkey isn't here: it's `hotkey.clipboard`.
nonisolated struct ClipboardSettings: Sendable, Equatable {
    var enabled: Bool
    var paused: Bool
    var retention: ClipRetention
    /// Bundle ids whose copies are never recorded while they're the frontmost app (password managers to start with).
    var excludedApps: [String]
    /// Read the text in copied images (later, in a batch), so search finds it.
    var ocr: Bool
    /// `Clipboard.noindex`: `-clipboardDirectory`, else beside the index when `-indexDir` moves it (so a dev run never
    /// opens the real one), else Application Support.
    var directory: URL

    static func load() -> ClipboardSettings {
        let defaults = AppSettings.defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        let days = defaults.object(forKey: "clipboardRetentionDays") == nil
            ? ClipRetention.default.rawValue : defaults.integer(forKey: "clipboardRetentionDays")
        return ClipboardSettings(
            enabled: bool("clipboardEnabled", true),
            paused: bool("clipboardPaused", false),
            retention: ClipRetention(rawValue: days) ?? .default,
            excludedApps: defaults.stringArray(forKey: "clipboardExcludedApps")
                ?? ClipPrivacy.defaultExcludedBundleIDs.sorted(),
            ocr: bool("clipboardOCR", true),
            directory: defaults.string(forKey: "clipboardDirectory").map(AppSettings.folderURL)
                ?? defaults.string(forKey: "indexDir").map { AppSettings.folderURL($0).appendingPathComponent("Clipboard.noindex") }
                ?? AppSettings.supportDirectory.appendingPathComponent("Clipboard.noindex"))
    }

    static func save(enabled: Bool) { AppSettings.defaults.set(enabled, forKey: "clipboardEnabled") }
    static func save(paused: Bool) { AppSettings.defaults.set(paused, forKey: "clipboardPaused") }
    static func save(retention: ClipRetention) { AppSettings.defaults.set(retention.rawValue, forKey: "clipboardRetentionDays") }
    static func save(excludedApps: [String]) { AppSettings.defaults.set(excludedApps, forKey: "clipboardExcludedApps") }
    static func save(ocr: Bool) { AppSettings.defaults.set(ocr, forKey: "clipboardOCR") }
}

extension ClipRetention {
    var title: String {
        switch self {
        case .forever: "Forever"
        case .oneDay: "1 day"
        default: "\(rawValue) days"
        }
    }
}

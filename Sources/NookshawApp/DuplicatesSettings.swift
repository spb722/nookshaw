import NookshawKit
import Foundation

/// The duplicate finder's settings, read and saved through `AppSettings.defaults`, so launch arguments override them
/// (`-duplicatesThreshold 0.97`) and `-defaultsSuite` keeps test runs apart.
nonisolated struct DuplicateSettings: Sendable {
    /// How alike two pictures' vectors must be to show as look-alikes (cosine similarity, 0.90…0.99).
    var threshold: Float
    /// "Prefer keeping files in": the copy in one of these is the one suggested to keep.
    var preferredFolders: [URL]

    static let thresholds: ClosedRange<Float> = 0.90...0.99
    static let sliderRange = Double(thresholds.lowerBound)...Double(thresholds.upperBound)

    static func load() -> DuplicateSettings {
        let defaults = AppSettings.defaults
        let saved = defaults.object(forKey: "duplicatesThreshold") == nil
            ? DuplicateScanner.defaultThreshold : defaults.float(forKey: "duplicatesThreshold")
        let folders = defaults.stringArray(forKey: "duplicatesPreferredFolders")
            ?? defaults.string(forKey: "duplicatesPreferredFolders").map { $0.split(separator: ":").map(String.init) }
            ?? []
        return DuplicateSettings(threshold: clamped(saved),
                                 preferredFolders: folders.filter { !$0.isEmpty }.map(AppSettings.folderURL))
    }

    /// The scanner refuses anything outside 0.90…0.99 (and NaN), so a hand-edited value can't stop scans.
    static func clamped(_ threshold: Float) -> Float {
        threshold.isFinite ? min(max(threshold, thresholds.lowerBound), thresholds.upperBound)
            : DuplicateScanner.defaultThreshold
    }

    static func save(threshold: Float) {
        AppSettings.defaults.set(clamped(threshold), forKey: "duplicatesThreshold")
    }

    static func save(preferredFolders: [URL]) {
        AppSettings.defaults.set(preferredFolders.map(\.path), forKey: "duplicatesPreferredFolders")
    }
}

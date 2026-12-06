import Foundation

extension HotkeyName { static let dropShelf: HotkeyName = "dropShelf" }

/// The drop shelf's settings, read through `AppSettings.defaults` so launch arguments override them and
/// `-defaultsSuite` keeps test runs apart. The hotkey isn't here: it's `hotkey.dropShelf`, off ("") by default.
nonisolated struct ShelfSettings: Sendable {
    /// Where `shelf.json` and the saved text and image drops live: `-shelfDirectory` in dev runs, so a run never
    /// touches the real shelf.
    var directory: URL
    /// Set when `-shelfDirectory` chose the folder: the debug hooks fill only a shelf like that.
    var isolated: Bool

    static let defaultHotkey = ""

    static func load() -> ShelfSettings {
        let override = AppSettings.defaults.string(forKey: "shelfDirectory").map(AppSettings.folderURL)
        return ShelfSettings(directory: override ?? AppSettings.supportDirectory.appendingPathComponent("Shelf"),
                             isolated: override != nil)
    }
}

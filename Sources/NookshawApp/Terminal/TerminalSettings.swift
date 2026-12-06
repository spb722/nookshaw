import NookshawKit
import Foundation

/// Terminal commands' settings, read through `AppSettings.defaults` so launch arguments move everything a test touches:
/// `-controlSocket` (the socket), `-commandLineToolHome` (the home folder whose `.local/bin` gets the link),
/// `-commandLineToolHelper` (the `nook` the link points to) and `-commandLineShell` (the login shell asked for PATH).
nonisolated struct TerminalSettings: Sendable {
    var socket: URL
    var toolHome: URL
    var toolHelper: URL
    var loginShell: String

    static func load() -> TerminalSettings {
        let defaults = AppSettings.defaults
        return TerminalSettings(
            socket: defaults.string(forKey: "controlSocket").map(AppSettings.folderURL) ?? ControlCommands.defaultSocket,
            toolHome: defaults.string(forKey: "commandLineToolHome").map(AppSettings.folderURL)
                ?? FileManager.default.homeDirectoryForCurrentUser,
            toolHelper: defaults.string(forKey: "commandLineToolHelper").map(AppSettings.folderURL)
                ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/nook"),
            loginShell: defaults.string(forKey: "commandLineShell") ?? CommandLineTool.loginShell)
    }
}

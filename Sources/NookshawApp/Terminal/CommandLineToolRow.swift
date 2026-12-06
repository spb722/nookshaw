import AppKit
import NookshawKit
import Observation
import SwiftUI

/// The state behind Settings → General's "Command-line tool" row: the link's state, and whether its folder is on the
/// login shell's PATH (asked once each time the row appears, and again after installing).
@Observable
final class CommandLineToolModel {
    private(set) var state = CommandLineTool.State.notInstalled
    /// Nil until the login shell has answered (or failed to).
    private(set) var onPath: Bool?
    private(set) var checkingPath = false
    private(set) var problem: String?

    @ObservationIgnored let tool: CommandLineTool
    @ObservationIgnored let helper: URL
    @ObservationIgnored private let shell: String

    init(settings: TerminalSettings) {
        tool = CommandLineTool(home: settings.toolHome)
        helper = settings.toolHelper
        shell = settings.loginShell
    }

    /// Done looking (debug snapshots wait for this): the PATH is only asked about while there's a working link.
    var isLoaded: Bool { !checkingPath && (onPath != nil || !(state == .installed || isOtherCopy)) }

    /// The link's place as the user knows it: `~/.local/bin/nook`.
    var linkPath: String {
        tool.link.path.hasPrefix(tool.home.path + "/") ? "~" + tool.link.path.dropFirst(tool.home.path.count) : tool.link.path
    }

    var sudoLine: String { CommandLineTool.sudoLine(helper: helper) }

    func refresh() {
        state = tool.state(helper: helper)
        checkPath()
    }

    func install() {
        perform("install") { try $0.tool.install(helper: $0.helper) }
        if problem == nil { checkPath() }
    }

    func uninstall() {
        perform("uninstall") { try $0.tool.uninstall(helper: $0.helper) }
    }

    private func perform(_ action: String, _ body: (CommandLineToolModel) throws -> Void) {
        do {
            try body(self)
            problem = nil
            log("command-line tool: \(action) done")
        } catch {
            problem = error.localizedDescription
            log("command-line tool: \(action) failed: \(error.localizedDescription)")
        }
        state = tool.state(helper: helper)
    }

    /// Runs the user's login shell (their startup files), so only when there's a link to tell about, off the main
    /// thread, with `loginShellPath`'s time limit. No answer counts as "not on PATH": the note is the safe default.
    private func checkPath() {
        guard state == .installed || isOtherCopy, !checkingPath else { return }
        checkingPath = true
        let shell = self.shell, folder = tool.folder, home = tool.home
        Task.detached {
            let path = CommandLineTool.loginShellPath(shell: shell)
            let found = path.map { CommandLineTool.path($0, contains: folder, home: home) } ?? false
            await MainActor.run {
                self.onPath = found
                self.checkingPath = false
                log("command-line tool: \(path == nil ? "login shell gave no PATH" : found ? "on PATH" : "not on PATH")")
            }
        }
    }

    private var isOtherCopy: Bool {
        if case .otherCopy = state { return true }
        return false
    }
}

/// Settings → General's "Command line" card: Install / Uninstall / Repair `~/.local/bin/nook`, the PATH note, and the
/// `sudo ln` line for those who want it in /usr/local/bin.
struct CommandLineToolSection: View {
    let model: CommandLineToolModel

    var body: some View {
        GroupCard("Command line") {
            SettingRow("Command-line tool", description: isBroken ? nil : status) {
                HStack(spacing: 8) {
                    switch model.state {
                    case .notInstalled:
                        Button("Install") { model.install() }
                            .buttonStyle(.nook(.secondary))
                    case .installed:
                        Button("Uninstall") { model.uninstall() }
                            .buttonStyle(.nook(.secondary))
                    case .otherCopy, .broken:
                        Button("Uninstall") { model.uninstall() }
                            .buttonStyle(.nook(.secondary))
                        Button(isBroken ? "Repair" : "Use This Copy") { model.install() }
                            .buttonStyle(.nook(.primary))
                    case .inTheWay:
                        EmptyView()
                    }
                }
            }
            if let problem = model.problem ?? (isBroken ? status : nil) {
                ProblemRow(text: problem)
            }
            if model.onPath == false, model.state != .notInstalled, !isBroken, model.state != .inTheWay {
                // The check runs a login shell, which doesn't read ~/.zshrc: a PATH set there isn't seen, so this
                // says what to do if nook doesn't work rather than claiming it won't.
                CopyableLine(note: "~/.local/bin isn't on your login shell's PATH. If nook isn't found in a new "
                                   + "terminal window, add this line to ~/.zprofile:",
                             line: CommandLineTool.pathLine)
            }
            CopyableLine(note: "Or put it in /usr/local/bin (asks for your password)", line: model.sudoLine)
        }
        .onAppear { model.refresh() }
    }

    private var isBroken: Bool {
        if case .broken = model.state { return true }
        return false
    }

    private var status: String {
        switch model.state {
        case .notInstalled: "nook open, nook find. Installs \(model.linkPath)."
        case .installed: "Installed at \(model.linkPath)"
        case .otherCopy(let target):
            "\(model.linkPath) points to another Nookshaw: \(tildePath(String(target.dropLast("/Contents/Helpers/nook".count))))"
        case .broken: "The command-line tool points to a missing app"
        case .inTheWay: "Another nook is in the way at \(model.linkPath); Nookshaw leaves it alone."
        }
    }
}

/// A note, and a line of shell to paste on a dark strip, with a Copy button. Nookshaw never runs it or edits shell
/// files itself.
private struct CopyableLine: View {
    let note: String
    let line: String
    @State private var copied = false

    var body: some View {
        CardRow(verticalPadding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text(line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Self.stripText)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.strip))
                        .help(line)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line, forType: .string)
                        copied = true
                    }
                    .buttonStyle(.nook(.secondary))
                }
            }
        }
    }

    /// The mock's terminal strip: neutral-900 on cream, and a step below the umber ground in dark, so it stays a dark
    /// strip in both; sage-200 text on it.
    private static let strip = Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: Palette.neutral[900],
                                                                            dark: Palette.Swatch(0x171410)),
                                                               name: "terminalStrip"))
    private static let stripText = Theme.swatch(Palette.sage[200])
}

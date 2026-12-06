import AppKit
import NookshawKit

/// -controlSocket PATH           the control socket (dev runs: inside .dev/, never the real one)
/// -debugWindow terminal:STATE   set up the command-line tool in STATE and snapshot Settings → General's row:
///                               notInstalled, installed, broken, notOnPath, otherCopy or inTheWay. Only with
///                               -commandLineToolHome DIR (a scratch home: its .local/bin gets the link),
///                               -commandLineToolHelper DIR/…/Nookshaw.app/Contents/Helpers/nook and
///                               -commandLineShell DIR/shell (a fake login shell this hook writes), all inside DIR
/// -debugTerminal "lock,dupes,ai,dry"   set the feature commands up for a test run, so `nook lock|dupes|ask|join` can
///                               be driven from the CLI: lock (needs -debugOffscreen YES) locks on a simulated block,
///                               never the real tap; dupes scans -debugDuplicates' fixture (in -duplicatesDebugDirectory)
///                               instead of the index; dupeswait also has the power rules say "on battery (debug)"
///                               for the first -debugTerminalWaitFor S seconds (default 4); ai answers with the fake model over sample passages (with
///                               -debugAISample YES, -aiEnabled YES, -aiDirectory; ai,ai-nomodel: the same passages
///                               but no model at all); dry makes Join only log what it would open
extension DebugHooks {
    static let terminal = FeatureDebugHooks(
        windows: ["terminal": { parts, app in
            let state = parts.count > 1 ? parts[1] : "notInstalled"
            let model = app.terminal.tool
            if let problem = DebugTerminal.prepare(state, model: model, settings: app.terminal.settings) {
                log("debug terminal: \(problem)")
            }
            app.showSettings(.general)
            model.refresh()
            log("debug terminal: \(state) → \(model.state), listening \(app.terminal.isListening)")
            return DebugWindowPage(loaded: { app.settingsWindow.state.isLoaded && model.isLoaded }, draw: { url in
                log("debug terminal: on PATH \(model.onPath.map { "\($0)" } ?? "not checked")")
                try app.settingsWindow.snapshot(to: url)
            })
        }],
        run: { app in
            guard let list = UserDefaults.standard.string(forKey: "debugTerminal") else { return }
            DebugTerminal.setUp(Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }), app)
        })
}

private enum DebugTerminal {
    static func setUp(_ parts: Set<String>, _ app: AppController) {
        if parts.contains("lock") {
            if AppController.offscreen {
                app.keyboardLock.debugBlocker = { SimulatedKeyboardBlocker(onEvent: $0) }
                log("debug terminal: lock uses a simulated block (real tap allowed: \(KeyboardLockTap.allowed))")
            } else {
                log("debug terminal: lock needs -debugOffscreen YES; not set up")
            }
        }
        if parts.contains("dupes") {
            if let folder = DebugDuplicates.fixture() {
                app.duplicates.debugIndex = folder.appendingPathComponent("index")
                app.duplicates.folder = folder.appendingPathComponent("files").path
            }
        }
        if parts.contains("dupeswait") {
            // As a real power change would, through `powerChanged`; then what the rules really say.
            app.powerChanged.forEach { $0("on battery (debug)") }
            let defaults = UserDefaults.standard
            let after = defaults.object(forKey: "debugTerminalWaitFor") == nil ? 4 : defaults.double(forKey: "debugTerminalWaitFor")
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                let now = PowerPolicy.backfillBlocker(indexOnBattery: app.model.settings.indexOnBattery)
                log("debug terminal: power back to \(now ?? "may run")")
                app.powerChanged.forEach { $0(now) }
            }
        }
        if parts.contains("ai") {
            DebugAI.prepare(app.ai)
            // ai-nomodel: the sample passages without the fake model, so the real (missing) local model is asked for.
            if parts.contains("ai-nomodel") { app.ai.debugProvider = nil }
            log("debug terminal: ask with \(app.ai.debugProvider?.label ?? "no fake model (needs -debugAISample YES)")")
        }
        if parts.contains("dry") {
            MeetingJoin.dryRun = true
            Opener.dryRun = true
        }
    }

    /// Puts the scratch home in `state`. Nil when done, else why not (then nothing is touched).
    static func prepare(_ state: String, model: CommandLineToolModel, settings: TerminalSettings) -> String? {
        let defaults = UserDefaults.standard
        let home = settings.toolHome.path
        // Never the real home: every path this writes must be inside the scratch one.
        guard defaults.string(forKey: "commandLineToolHome") != nil, home != NSHomeDirectory(),
              settings.toolHelper.path.hasPrefix(home + "/"), settings.loginShell.hasPrefix(home + "/"),
              CommandLineTool.isOurs(settings.toolHelper.path) else {
            return "needs -commandLineToolHome, and -commandLineToolHelper and -commandLineShell inside it"
        }
        let manager = FileManager.default
        let link = model.tool.link
        do {
            try manager.createDirectory(at: settings.toolHelper.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: settings.toolHelper.path) {
                manager.createFile(atPath: settings.toolHelper.path, contents: Data())
            }
            try manager.createDirectory(at: model.tool.folder, withIntermediateDirectories: true)
            try? manager.removeItem(at: link)
            let onPath = state == "notOnPath" ? "/usr/bin:/bin" : "\(home)/.local/bin:/usr/bin:/bin"
            try Data("#!/bin/sh\nprintf %s '\(onPath)'\n".utf8).write(to: URL(fileURLWithPath: settings.loginShell))
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: settings.loginShell)
            switch state {
            case "installed", "notOnPath":
                try model.tool.install(helper: settings.toolHelper)
            case "broken":
                try manager.createSymbolicLink(atPath: link.path,
                                               withDestinationPath: home + "/Moved/Nookshaw.app/Contents/Helpers/nook")
            case "otherCopy":
                let other = home + "/Other/Nookshaw.app/Contents/Helpers/nook"
                try manager.createDirectory(atPath: (other as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true)
                manager.createFile(atPath: other, contents: Data())
                try manager.createSymbolicLink(atPath: link.path, withDestinationPath: other)
            case "inTheWay":
                try Data("#!/bin/sh\necho another nook\n".utf8).write(to: link)
            default: break
            }
        } catch {
            return "can't set up \(state): \(error.localizedDescription)"
        }
        return nil
    }
}

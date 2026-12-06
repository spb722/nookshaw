import AppKit
import NookshawKit

/// The `nook` command's way into the running app: a Unix socket only this user can reach (`ControlServer`), the
/// registry of what it may run, the built-in commands (`hello`, `open`, `find`) and the features' ones
/// (`TerminalFeatureCommands.swift`). The socket sleeps until a client
/// connects: no polling, no timers. It goes away when Nookshaw quits.
final class TerminalController {
    let settings: TerminalSettings
    let registry = ControlRegistry()
    /// Settings → General's "Command-line tool" row.
    let tool: CommandLineToolModel
    unowned let app: AppController
    private var server: ControlServer?
    private var quitObserver: NSObjectProtocol?

    init(app: AppController, settings: TerminalSettings) {
        self.app = app
        self.settings = settings
        tool = CommandLineToolModel(settings: settings)
    }

    var isListening: Bool { server != nil }

    func start() {
        registerBuiltIns()
        registerFeatures()
        app.clipboard?.registerCommands(in: registry)
        let path = settings.socket.path
        let registry = self.registry
        let server = ControlServer(path: path, logger: { log("control: \($0)") }) { request, emit in
            try await registry.handle(request, emit: emit)
        }
        do {
            try FileManager.default.createDirectory(at: settings.socket.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try server.start()
            self.server = server
            log("control: listening on \(tildePath(path))")
        } catch {
            // Another Nookshaw has it, or the path is too long: this one runs without the channel.
            log("control: not listening (\(error.localizedDescription))")
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        guard let server else { return }
        server.stop()
        self.server = nil
        log("control: stopped")
    }

    // MARK: Commands

    private func registerBuiltIns() {
        registry.register("hello") { [registry] _, _ in
            .object(["app_version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                                            as? String ?? "dev"),
                     "protocol": .array([.integer(Int64(ControlProtocol.version))]),
                     "commands": registry.describe()])
        }
        // The panel, as the hotkey shows it, with the words typed in.
        registry.register("open") { [weak self] request, _ in
            guard let app = self?.app else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            let query = request.text("q")
            app.panel.show()
            if let query { app.panel.query = query }
            return .object(["shown": .bool(true), "query": query.map(ControlValue.string) ?? .null])
        }
        // The panel's final results on the app's open index, as `nook search --json` rows.
        registry.register("find") { [weak self] request, _ in
            guard let app = self?.app else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            guard let words = request.text("q") else { throw ControlFailure(.usage, "Find what? nook find <words>") }
            let code = request.flag("code")
            if code, !app.model.hasCode {
                throw ControlFailure(.disabled, "Code search is off. Turn it on in Nookshaw's Settings → Code.")
            }
            let limit = min(max(request.integer("limit") ?? 10, 1), 100)
            let started = Date()
            let hits = await app.engine.find(words, code: code, limit: limit)
            log("control: find \(hits.count) hits\(code ? " (code)" : "") in \(ms(since: started))")
            guard !hits.isEmpty else { throw ControlFailure(.empty, "No matches.") }
            return .array(hits.map(ControlValue.init(hit:)))
        }
    }
}

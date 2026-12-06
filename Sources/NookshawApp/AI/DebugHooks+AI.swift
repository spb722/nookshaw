import AppKit
import NookshawKit

/// -debugWindow ai             open Settings → AI and snapshot it; logs the AI state (switch, provider, model download,
///                             whether a provider exists) so a run shows AI off and nothing downloading
/// -debugWindow ai:disclosure  snapshot the disclosure a cloud request shows (two sample files), never sent
/// -debugWindow ai:power       snapshot the warning a local request gets when the Mac is warm
/// -debugWindow ai:ask         ask -debugAIQuestion (default: when does my lease end?) in the Ask window, snapshot the
///                             answer; with -debugAISample YES over sample passages instead of the index. With
///                             -debugOpen dry|YES, then choose source chip -debugAICite (1) as a click would
/// -debugWindow ai:summarize   summarize a sample file (-debugAISample YES) in the result window
/// -debugWindow ai:check       check a sample contract for -debugAIQuestion (default: a signature date); with
///                             -debugOpen dry|YES, then press "Open at page n →"
/// -debugWindow ai:batch       a categorize batch over -debugAIBatchItems (12) sample files, paused after
///                             -debugAIBatchPauseAfter (5) of them; snapshot the batch window; with
///                             -debugAIBatchResume YES, then press Resume and log how the batch ends
/// -debugWindow ai:batchconfirm  snapshot the confirmation Start… asks (-debugAIBatchItems files), never started
/// -debugWindow ai:rename      suggested names for four sample screenshots, for review (nothing renamed); with
///                             -debugAIUntick N, row N (1-based) is unticked first and the Rename button's title logged
/// -debugWindow ai:renamed     the same, renamed (sample copies only) and snapshot; then undone
/// -debugAIReply TEXT          the fake model's Ask answer (with -debugAISample, -debugWindow ai:* runs use a fake
///                             model, "Local · Fake (debug)", never a real one)
/// -debugAIKey KEY             save KEY as the chosen cloud provider's key, a second after launch; only with
///                             -aiKeychainService <a test service>, so the real Keychain item is never touched
/// -debugSeedTags "Invoice=docs/a.pdf,b.txt;Receipt=c.pdf"   at launch, give these indexed files these categories
///                             (paths relative to the first searched folder, or absolute) in the run's own ai.sqlite;
///                             only with -aiDirectory, so the real store is never touched
/// -debugAIShowCategory NAME   with -debugWindow ai: once Settings is drawn, open category NAME in the search window
///                             as its count's button does, then log the window's state
/// Settings for a run: -aiEnabled YES, -aiProvider local|openai|anthropic, -aiKeychainService <service>, and
/// -aiDirectory <folder> for ai.sqlite (the sample files go in it too).
extension DebugHooks {
    static let ai = FeatureDebugHooks(
        windows: ["ai": { parts, app in
            let ai = app.ai!
            log("debug ai: \(ai.isOn ? "on" : "off"), provider \(ai.config.provider.rawValue), "
                + "model \(ModelFiles.ai.isPlaceholder ? "not chosen" : "\(ai.download.phase)"), "
                + "download \(ai.download.isActive ? "running" : "not running"), "
                + "provider made: \(ai.providers?.existing != nil), menu items: \(ai.menuItems().count)")
            log("debug ai: menu " + ai.menuItems().map(\.title).filter { !$0.isEmpty }.joined(separator: " | ")
                + "; result menu " + ai.resultItems(URL(fileURLWithPath: "/tmp/sample.pdf")).map(\.title)
                    .joined(separator: " | "))
            let page = parts.count > 1 ? parts[1] : ""
            if ["ask", "summarize", "check", "batch", "rename", "renamed"].contains(page) { DebugAI.prepare(ai) }
            switch page {
            case "disclosure":
                let panel = Confirm.makePanel(AIController.disclosureConfirmation(AIDisclosure(
                    provider: "Cloud · Anthropic · claude-sonnet-5-5", items: ["lease.pdf", "Meeting notes.docx"])))
                return DebugWindowPage(loaded: { true }, draw: { try Snapshot.write(panel, to: $0) })
            case "batchconfirm":
                let count = UserDefaults.standard.object(forKey: "debugAIBatchItems") == nil
                    ? 12 : UserDefaults.standard.integer(forKey: "debugAIBatchItems")
                let panel = Confirm.makePanel(AICategorizer.confirmation(count: count, provider: ai.providerLabel))
                return DebugWindowPage(loaded: { true }, draw: { try Snapshot.write(panel, to: $0) })
            case "power":
                let panel = Confirm.makePanel(AIController.powerConfirmation(.warn(AIPowerRules.warm),
                                                                             cloudAvailable: false))
                return DebugWindowPage(loaded: { true }, draw: { try Snapshot.write(panel, to: $0) })
            case "ask":
                let window = ai.askWindow
                window.show(question: UserDefaults.standard.string(forKey: "debugAIQuestion")
                            ?? "When does my lease end?", ask: true)
                return DebugWindowPage(loaded: {
                    let phase = window.model.phase
                    if case .failed(let why) = phase { log("debug ai: ask failed: \(why)") }
                    if phase == .done, let answer = window.model.answer {
                        log("debug ai: ask \(answer.notFound ? "not found" : "answered") with "
                            + "\(answer.citations.count) citations by \(answer.provider ?? "no model")")
                    }
                    return phase == .done || phase != .searching && phase != .answering && phase != .idle
                }, draw: { url in
                    try window.snapshot(to: url)
                    DebugAI.openCited(window)
                }, close: { window.close() })
            case "summarize", "check":
                let window = ai.fileWindow
                if page == "summarize" {
                    window.summarize(DebugAI.file("Q3 budget review.pdf", in: ai), kind: .pdf)
                } else {
                    window.check(DebugAI.file("contract.pdf", in: ai), kind: .pdf,
                                 question: UserDefaults.standard.string(forKey: "debugAIQuestion")
                                    ?? "Does this contract have a signature date?")
                }
                return DebugWindowPage(loaded: {
                    if window.model.phase == .done, let check = window.model.check {
                        log("debug ai: check \(check.verdict.title), verified \(check.verified), at \(check.place)")
                    }
                    return window.model.phase != .running && window.model.phase != .idle
                }, draw: { url in
                    try window.snapshot(to: url)
                    if page == "check", let how = DebugAI.openMode() {
                        log("debug ai: pressing “Open at \(AIFileView.spoken(window.model.check?.place ?? ""))” (\(how))")
                        window.openQuote()
                    }
                }, close: { window.close() })
            case "batch":
                let pauseAfter = UserDefaults.standard.object(forKey: "debugAIBatchPauseAfter") == nil
                    ? 5 : UserDefaults.standard.integer(forKey: "debugAIBatchPauseAfter")
                DebugAI.startBatch(ai, pauseAfter: pauseAfter)
                return DebugWindowPage(loaded: {
                    let categorizer = ai.categorizer
                    return !categorizer.isRunning && (categorizer.paused != nil || categorizer.progress?.status.isEnd == true)
                }, draw: { url in
                    try ai.categorizer.snapshot(to: url)
                    if UserDefaults.standard.bool(forKey: "debugAIBatchResume") { DebugAI.resumeBatch(ai) }
                }, close: { ai.categorizer.close() })
            case "rename", "renamed":
                let window = ai.renameWindow
                window.suggest(DebugAI.screenshots(in: ai))
                var applied = false
                return DebugWindowPage(loaded: {
                    guard window.model.phase == .review || window.model.phase == .renamed else { return false }
                    log("debug ai: suggested " + window.model.rows.map { "\($0.url.lastPathComponent) → \($0.newName)" }
                        .joined(separator: ", "))
                    if !applied {
                        applied = true
                        if page == "rename" {
                            DebugAI.untick(window.model)
                        } else {
                            window.model.rename()
                            DebugAI.logOutcome("renamed", window.model.outcome)
                        }
                    }
                    return page == "rename" || window.model.phase == .renamed
                }, draw: { url in
                    try window.snapshot(to: url)
                    // Then Undo, as the user would press it, so a run shows both ways.
                    if page == "renamed" {
                        window.model.undo()
                        DebugAI.logOutcome("undone", window.model.outcome)
                    }
                }, close: { window.close() })
            default:
                app.showSettings(.ai)
                return DebugWindowPage(loaded: { app.settingsWindow.state.isLoaded },
                                       draw: { url in
                    try app.settingsWindow.snapshot(to: url)
                    if let name = UserDefaults.standard.string(forKey: "debugAIShowCategory") {
                        ai.showCategory(name)
                        DebugAI.logWhenListed(app.searchWindow.search, deadline: Date().addingTimeInterval(20))
                    }
                })
            }
        }],
        run: { app in
            DebugAI.seedTags(app)
            guard let key = UserDefaults.standard.string(forKey: "debugAIKey") else { return }
            guard let service = UserDefaults.standard.string(forKey: "aiKeychainService"),
                  service != KeychainKeyStore.defaultService else {
                return log("debug ai: -debugAIKey needs -aiKeychainService <a test service>; not saved")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                log("debug ai: saving a key under \(service)")
                app.ai.saveKey(key, for: app.ai.config.provider.isCloud ? app.ai.config.provider : .anthropic)
            }
        })
}

/// The fake model and sample files of the `-debugWindow ai:*` pages. Sample files are made in the AI folder of the
/// run (`-aiDirectory`), never anywhere else, and only those are ever renamed.
enum DebugAI {
    /// Once the search window has its results: what it lists for the category opened.
    static func logWhenListed(_ search: SearchModel, deadline: Date) {
        guard search.hasResults || Date() > deadline else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { logWhenListed(search, deadline: deadline) }
        }
        log("debug ai: window query \"\(search.query)\" · category view \(search.isCategoryView) · "
            + "\(search.rows.count) files · " + search.rows.map(\.name).joined(separator: ", "))
    }

    /// `-debugSeedTags`: categories for indexed sample files, in the run's own store only.
    static func seedTags(_ app: AppController) {
        guard let spec = UserDefaults.standard.string(forKey: "debugSeedTags"), !spec.isEmpty else { return }
        guard UserDefaults.standard.string(forKey: "aiDirectory") != nil, let store = app.ai.store.open() else {
            return log("debug ai: -debugSeedTags needs -aiDirectory <a scratch folder>; nothing tagged")
        }
        let root = app.model.settings.roots.first?.path ?? ""
        var categories: [String: [String]] = [:]   // path → its categories
        for entry in spec.split(whereSeparator: { $0 == ";" || $0 == "&" }) {   // "&" inside scripts/snapshot-ui.sh rows
            let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            for file in parts[1].split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                let path = file.hasPrefix("/") ? file : (root as NSString).appendingPathComponent(file)
                categories[path, default: []].append(parts[0])
            }
        }
        for (path, names) in categories { try? store.setBatchTags(names, for: path) }
        log("debug ai: seeded tags " + ((try? store.tagCounts()) ?? [:]).sorted { $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }

    static func prepare(_ ai: AIController) {
        guard UserDefaults.standard.bool(forKey: "debugAISample") else { return }
        ai.debugProvider = fake()
        ai.categorizer.confirm = { count, provider in
            log("debug ai: confirm categorize \(count) items with \(provider): yes")
            return true
        }
        let lease = pdf("lease.pdf", pages: ["Lease agreement for Flat 4.",
                                             "Clause 3. The term of this lease ends on 31 March 2027, unless renewed "
                                                + "in writing by both parties."], in: ai)
        let call = file("Call with landlord.m4a", in: ai)
        let note = file("Flat notes.md", in: ai)
        ai.actions.debugPassages = [
            passage(1, lease, .pdf, .page, loc: 2, "Clause 3. The term of this lease ends on 31 March 2027, unless "
                    + "renewed in writing by both parties."),
            passage(2, call, .audio, .audio, loc: 725, "…and we agreed the rent stays at 1,450 a month until the lease "
                    + "ends."),
            passage(3, note, .doc, .chunk, loc: 1, "Flat 4: boiler serviced in May. Ask about the parking space."),
        ]
        ai.actions.debugText[file("Q3 budget review.pdf", in: ai).path] = (1...6).map {
            TextPiece("Page \($0): the Q3 budget review covers hosting, salaries and travel. Hosting rose 12% after "
                      + "the move to the new region; travel fell by a third.", loc: Double($0))
        }
        let contract = pdf("contract.pdf", pages: ["Service agreement between Rahim Studio and Northwind Ltd.",
                                                   "Schedule of work.", "The fee is 4,000 a month, paid in advance.",
                                                   "Signed on 3 May 2026 by both parties."], in: ai)
        ai.actions.debugText[contract.path] = [
            TextPiece("Service agreement between Rahim Studio and Northwind Ltd.", loc: 1),
            TextPiece("The fee is 4,000 a month, paid in advance.", loc: 3),
            TextPiece("Signed on 3 May 2026 by both parties.", loc: 4),
        ]
    }

    /// One fake for every action, answering by the prompt as a good model would.
    static func fake() -> FakeLLM {
        let askReply = UserDefaults.standard.string(forKey: "debugAIReply")
            ?? "Your lease ends on 31 March 2027 [1]. The rent stays at 1,450 a month until then [2]."
        let fake = FakeLLM(label: "Local · Fake (debug)") { messages in
            let system = messages.first?.content ?? ""
            let user = messages.last?.content ?? ""
            if system.contains("numbered passages") { return askReply }
            if system.contains("VERDICT") {
                return "VERDICT: YES\nQUOTE: Signed on 3 May 2026 by both parties."
            }
            if system.contains("sort files into categories") {
                if user.contains("invoice") { return "Invoice" }
                if user.contains("receipt") { return "Receipt, Personal document" }
                if user.contains("Screenshot") { return "Screenshot" }
                return "Meeting notes"
            }
            if system.contains("suggest clear file names") {
                if user.contains("Stripe") { return "stripe-dashboard-error" }
                if user.contains("flight") { return "flight-confirmation-lisbon" }
                if user.contains("chart") { return "q3-revenue-chart" }
                return "Name: Terminal build failure.png"
            }
            if system.contains("combine summaries") {
                return "The Q3 budget review: hosting rose 12% after the move to a new region, travel fell by a third."
            }
            return "Hosting rose 12% after the region move; travel fell by a third."
        }
        fake.delay = 0.01
        return fake
    }

    static func folder(_ name: String, in ai: AIController) -> URL {
        let url = ai.store.directory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func file(_ name: String, in ai: AIController) -> URL {
        let url = folder("debug-files", in: ai).appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) { try? Data(name.utf8).write(to: url) }
        return url
    }

    /// A real PDF with one line of text a page, so opening it at a page finds that page's words as Preview would.
    static func pdf(_ name: String, pages: [String], in ai: AIController) -> URL {
        let url = folder("debug-files", in: ai).appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return url }
        for text in pages {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12)]))
            context.textPosition = CGPoint(x: 48, y: 780)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    static func passage(_ number: Int, _ url: URL, _ kind: FileKind, _ segment: SegmentKind, loc: Double,
                        _ text: String) -> AskPassage {
        AskPassage(passage: NookshawKit.Passage(number: number, fileName: url.lastPathComponent,
                                    place: Ask.place(segment, kind: kind, loc: loc, locEnd: nil), text: text),
                   hit: .place(path: url.path, kind: kind, segment: segment, loc: loc),
                   segment: segment, loc: loc, locEnd: nil)
    }

    /// Four sample screenshots (fresh copies each run) and the text "read" from each.
    static func screenshots(in ai: AIController) -> [URL] {
        let folder = folder("debug-rename", in: ai)
        if let old = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            old.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let shots: [(String, String)] = [
            ("Screenshot 2026-10-17 at 10.42.png", "Stripe dashboard: payment failed, card declined"),
            ("Screenshot 2026-10-17 at 11.05.png", "Your flight to Lisbon is confirmed, TP 1351"),
            ("Screenshot 2026-10-18 at 09.12.png", "Q3 revenue chart by month"),
            ("Screenshot 2026-10-18 at 16.30.png", "error: build failed, 3 errors"),
        ]
        // A name already in the folder, so one suggestion gets a -2.
        try? Data().write(to: folder.appendingPathComponent("stripe-dashboard-error.png"))
        return shots.map { name, text in
            let url = folder.appendingPathComponent(name)
            try? Data(name.utf8).write(to: url)
            ai.actions.debugText[url.path] = [TextPiece(text)]
            return url
        }
    }

    /// A batch over sample files, paused after `pauseAfter` of them, as if the user pressed Pause.
    static func startBatch(_ ai: AIController, pauseAfter: Int) {
        let count = max(1, UserDefaults.standard.object(forKey: "debugAIBatchItems") == nil
                            ? 12 : UserDefaults.standard.integer(forKey: "debugAIBatchItems"))
        let folder = folder("debug-batch", in: ai)
        let names = ["invoice", "receipt", "Screenshot", "notes"]
        var items: [BatchItem] = []
        for index in 1...count {
            let url = folder.appendingPathComponent("\(names[index % names.count])-\(index).txt")
            try? Data("sample \(index)".utf8).write(to: url)
            ai.actions.debugText[url.path] = [TextPiece("A sample \(names[index % names.count]) file.")]
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            items.append(BatchItem(path: url.path, mtime: values?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                   size: Int64(values?.fileSize ?? 0)))
        }
        guard let store = ai.store.open(),
              let job = try? store.createJob(scope: BatchScope(folders: [folder.path]), provider: ai.providerLabel,
                                             items: items) else { return log("debug ai: can't make a batch") }
        try? store.setJobState(job.id, .paused)
        let categorizer = ai.categorizer
        categorizer.debugPauseAfter = pauseAfter
        categorizer.show()
        categorizer.resume()
    }

    /// `-debugOpen dry|YES`, for the AI pages' open buttons: dry logs where it would open, and opens nothing.
    static func openMode() -> String? {
        guard let mode = UserDefaults.standard.string(forKey: "debugOpen") else { return nil }
        Opener.dryRun = mode == "dry"
        return Opener.dryRun ? "dry run" : "opening"
    }

    /// Chooses source chip `-debugAICite` (1) of the answer, as a click on it does.
    static func openCited(_ window: AskWindowController) {
        guard let how = openMode() else { return }
        let number = max(1, UserDefaults.standard.integer(forKey: "debugAICite"))
        guard let passage = window.model.passage(number) else { return log("debug ai: no source \(number) to open") }
        let row = ResultRow(passage.placeHit, terms: [])
        log("debug ai: choosing source \(number): \(passage.passage.fileName) \(passage.passage.place), "
            + "page \(row.page.map(String.init) ?? "none"), moment \(row.moment.map(ResultRow.clock) ?? "none") (\(how))")
        window.open(passage)
    }

    /// `-debugAIUntick N`: unticks row N of the review and logs what the Rename button then reads.
    static func untick(_ model: RenameModel) {
        let number = UserDefaults.standard.integer(forKey: "debugAIUntick")
        log("debug ai: rename button reads “\(model.renameTitle)”")
        guard number > 0, number <= model.rows.count else { return }
        model.rows[number - 1].ticked = false
        log("debug ai: unticked \(model.rows[number - 1].url.lastPathComponent); "
            + "rename button reads “\(model.renameTitle)”")
    }

    /// Resume on the paused batch, then how it ends.
    static func resumeBatch(_ ai: AIController) {
        let categorizer = ai.categorizer
        log("debug ai: pressing Resume at \(categorizer.pausedCounts.map { "\($0.finished) of \($0.total)" } ?? "?")")
        categorizer.resume()
        func check() {
            if categorizer.isRunning || categorizer.paused != nil {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { check() }
            }
            let progress = categorizer.progress
            log("debug ai: batch after Resume: \(progress?.status.title ?? "none"), "
                + "\(progress.map { "\($0.counts.finished) of \($0.counts.total) files sorted" } ?? "")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }
    }

    static func logOutcome(_ what: String, _ outcome: Renamer.Outcome?) {
        guard let outcome else { return log("debug ai: \(what): nothing") }
        log("debug ai: \(what) " + outcome.renamed.map { "\($0.from.lastPathComponent) → \($0.to.lastPathComponent)" }
            .joined(separator: ", ") + (outcome.skipped.isEmpty ? "" : "; skipped \(outcome.skipped.count)"))
    }
}

import AppKit
import NookshawKit

/// -debugWindow clipboard        open the clipboard window and snapshot it (with -debugClipboardQuery, after searching;
///                               with -debugClipboardFakeEmbed, once the seeded items have their meaning data)
/// -debugWindow clipboard:paste  then Paste the selected item: without Accessibility the hint shows (⌘V is never
///                               pressed in an offscreen run)
/// -debugWindow clipboard:clear  snapshot Clear History's confirmation (nothing is cleared)
/// -debugClipboardSeed N         insert N sample items of every kind into the store first (only with
///                               -clipboardDirectory or -indexDir, so never into the real one): invoices, a bill, links,
///                               files (one of them missing), pictures, one pinned
/// -debugClipboardSeedOld D      also two items last copied D days ago, one of them pinned (for retention checks)
/// -debugClipboardQuery TEXT     search for TEXT in the window
/// -debugClipboardFakeEmbed YES  meaning data from a small fake model (words for paying, meeting, lunch share a meaning)
///                               instead of the text model, so meaning search can be checked with placeholder models
/// -debugClipboardCopy "text,link,image,files,concealed,transient,excluded,again,own"   put these on the run's private
///                               pasteboard one a second, as apps would (offscreen runs watch that one, never the real
///                               clipboard), then log what the store holds. `excluded` copies from 1Password (by
///                               -debugClipboardSource), `own` is Nookshaw's own Copy of the newest item
/// -debugClipboardSource ID      the bundle id copies count as coming from
/// -debugClipboardActions "copy,pin,delete,clear,clearAll"   after seeding, do these to the items and log the count
///                               after each (delete takes a file item and checks its file is still there);
///                               backspace, backspaceHeld, cmdBackspace, cmdBackspaceHeld press those keys in the
///                               window's key handling with nothing typed (held: a press and three repeats)
///                               keys checks arrow/Copy/Pin/Return/Escape handling; drag checks each kind's payload
///                               on a private pasteboard; privacy checks the Allow… destination (all offscreen only)
/// -debugClipboardRetention D    two seconds after launch, keep items D days (0 forever), as Settings would
/// -debugClipboardMenu TITLE     1.5 s after launch, run this menu item and log the menu before and after
/// -debugClipboardItemMenu YES   after seeding, log each kind's right-click menu, run Add to Shelf on a text, link,
///                               picture and file item (with -shelfDirectory) and log what the shelf holds, then run
///                               Summarize on the text, picture and link items when AI is on (with
///                               -debugClipboardFakeAI TEXT, answered by a fake model, never a real one); with a
///                               cloud -aiProvider it logs the disabled item and AIActions' refusal instead
/// Settings for a run: -clipboardDirectory <folder>, -clipboardEnabled, -clipboardPaused, -clipboardRetentionDays,
/// -clipboardOCR, -hotkey.clipboard ("" turns it off).
extension DebugHooks {
    static let clipboard = FeatureDebugHooks(
        drivesUI: ["debugClipboardQuery", "debugClipboardCopy", "debugClipboardActions", "debugClipboardMenu"],
        windows: ["clipboard": { parts, app in
            let clipboard = app.clipboard!
            let defaults = UserDefaults.standard
            let page = parts.count > 1 ? parts[1] : ""
            if page == "clear" {
                let panel = Confirm.makePanel(ClipboardController.clearConfirmation())
                return DebugWindowPage(loaded: { true }, draw: { try Snapshot.write(panel, to: $0) })
            }
            var searched = false
            var pasted = false
            let search = {
                searched = true
                if let text = defaults.string(forKey: "debugClipboardQuery") { clipboard.search(text) }
            }
            DebugClipboard.whenSeeded {
                clipboard.show()
                if !defaults.bool(forKey: "debugClipboardFakeEmbed") { search() }
            }
            return DebugWindowPage(loaded: {
                guard DebugClipboard.seeded, clipboard.isLoaded else { return false }
                if !searched {
                    // Meaning data first, then the search, as a later search would find it.
                    if DebugClipboard.pending == 0 { search() } else { DebugClipboard.countPending(clipboard) }
                    return false
                }
                guard !clipboard.isSearching else { return false }
                if page == "paste", !pasted, let clip = clipboard.selected {
                    pasted = true
                    clipboard.paste(clip)
                    return false
                }
                log("debug clipboard: window lists \(clipboard.items.count) items (\(clipboard.pinned.count) pinned): "
                    + clipboard.ordered.map { "\($0.kind.rawValue)\($0.pinned ? "*" : "")" }.joined(separator: " "))
                return page != "paste" || clipboard.hint != nil
            }, draw: { try clipboard.snapshot(to: $0) }, close: { clipboard.close() })
        }],
        run: { app in
            let clipboard = app.clipboard!
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "debugClipboardFakeEmbed") { clipboard.embed = DebugClipboard.fakeEmbed }
            if let source = defaults.string(forKey: "debugClipboardSource") { clipboard.watcher.sourceOverride = source }
            DebugClipboard.seed(clipboard, count: defaults.integer(forKey: "debugClipboardSeed"),
                                oldDays: defaults.object(forKey: "debugClipboardSeedOld") == nil
                                    ? nil : defaults.double(forKey: "debugClipboardSeedOld"))
            if defaults.object(forKey: "debugClipboardRetention") != nil {
                let days = defaults.integer(forKey: "debugClipboardRetention")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    clipboard.setRetention(ClipRetention(rawValue: days) ?? .default)
                    DebugClipboard.logStore(clipboard, after: 1, "after retention \(days)")
                }
            }
            if let title = defaults.string(forKey: "debugClipboardMenu") {
                let quit = defaults.bool(forKey: "debugQuit")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    log("debug clipboard: menu \(app.statusMenu.describeMenu())")
                    app.statusMenu.performItem(titled: title)
                    log("debug clipboard: menu after \(title): \(app.statusMenu.describeMenu())")
                    if quit { NSApp.terminate(nil) }
                }
            }
            if let list = defaults.string(forKey: "debugClipboardCopy") {
                DebugClipboard.whenSeeded { DebugClipboard.copies(list.split(separator: ",").map(String.init), clipboard) }
            }
            if defaults.bool(forKey: "debugClipboardItemMenu") {
                if let reply = defaults.string(forKey: "debugClipboardFakeAI") {
                    app.ai.debugProvider = FakeLLM(replies: [reply], label: "Local · Fake (debug)")
                }
                DebugClipboard.whenSeeded { Task { await DebugClipboard.itemMenus(clipboard) } }
            }
            if let list = defaults.string(forKey: "debugClipboardActions") {
                DebugClipboard.whenSeeded {
                    Task { await DebugClipboard.actions(list.split(separator: ",").map(String.init), clipboard) }
                }
            }
        })
}

/// Sample items and simulated copies of the `-debugClipboard*` hooks, in the run's own clipboard folder only.
enum DebugClipboard {
    private(set) static var seeded = true
    private(set) static var pending = 0
    private static var waiting: [() -> Void] = []

    static func whenSeeded(_ body: @escaping () -> Void) {
        if seeded { body() } else { waiting.append(body) }
    }

    static func countPending(_ clipboard: ClipboardController) {
        Task { pending = await clipboard.store.run { try $0.pendingWorkCount() } ?? 0 }
    }

    /// Only into a folder the run chose: never the real clipboard history.
    static func seed(_ clipboard: ClipboardController, count: Int, oldDays: Double?) {
        guard count > 0 || oldDays != nil else { return }
        let defaults = AppSettings.defaults
        guard defaults.string(forKey: "clipboardDirectory") != nil || defaults.string(forKey: "indexDir") != nil else {
            return log("debug clipboard: -debugClipboardSeed needs -clipboardDirectory; nothing seeded")
        }
        seeded = false
        pending = 1
        let picture = samplePicture("Error 502: Bad Gateway")
        let requested = count
        Task {
            let started = Date()
            let made = await clipboard.store.run { store in
                let files = store.directory.appendingPathComponent("debug-files")
                try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
                let invoice = files.appendingPathComponent("Q3 invoice.pdf")
                let notes = files.appendingPathComponent("Meeting notes.md")
                for file in [invoice, notes] where !FileManager.default.fileExists(atPath: file.path) {
                    try Data(file.lastPathComponent.utf8).write(to: file)
                }
                let samples: [(ClipStore) throws -> ClipRecord?] = [
                    { try $0.insert(text: "Invoice #1042 from Northwind, due 30 October", sourceName: "Mail") },
                    { try $0.insert(text: "the bill must be paid by Friday", sourceName: "Notes") },
                    { try $0.insert(url: URL(string: "https://github.com/spb722/Nookshaw")!, sourceName: "Safari") },
                    { try $0.insert(files: [invoice, notes], sourceName: "Finder") },
                    { store in try picture.flatMap { try store.insert(image: $0, sourceName: "Preview") } },
                    { try $0.insert(text: "Meeting moved to 3 pm, same room", sourceName: "Slack") },
                    { try $0.insert(files: [files.appendingPathComponent("Deleted report.pdf")], sourceName: "Finder") },
                    { try $0.insert(url: URL(string: "https://example.com/invoices/1042")!, sourceName: "Safari") },
                    { try $0.insert(text: "ssh deploy@build-01 'tail -f /var/log/app.log'", sourceName: "Terminal") },
                    { try $0.insert(text: "Lunch at noon?", sourceName: "Messages") },
                ]
                for index in 0..<max(0, requested) {
                    if let clip = try samples[index % samples.count](store), index == 2 { try store.pin(id: clip.id) }
                }
                if let oldDays {
                    // Its own connection with a clock that many days back; the run's store sees the rows at once.
                    let then = Date().addingTimeInterval(-oldDays * 86_400)
                    let old = try ClipStore(directory: store.directory, clock: { then })
                    try old.insert(text: "An old note nobody pinned", sourceName: "Notes")
                    if let pinned = try old.insert(text: "Old but pinned: 221B Baker Street", sourceName: "Notes") {
                        try old.pin(id: pinned.id)
                    }
                }
                return try store.count()
            }
            seeded = true
            log("debug clipboard: seeded, \(made ?? 0) items in the store, in \(ms(since: started))")
            let ready = waiting
            waiting = []
            ready.forEach { $0() }
        }
    }

    /// A small picture with words in it (for image text), as PNG, ready for the store.
    static func samplePicture(_ text: String) -> ClipImage? {
        let image = NSImage(size: NSSize(width: 360, height: 120), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (text as NSString).draw(at: NSPoint(x: 20, y: 45), withAttributes: [
                .font: NSFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: NSColor.black,
            ])
            return true
        }
        guard let tiff = image.tiffRepresentation,
              case .ready(let prepared) = ClipboardImages.prepare(tiff, type: ClipType.tiff, limits: ClipLimits())
        else { return nil }
        return prepared
    }

    // MARK: Simulated copies

    static func copies(_ kinds: [String], _ clipboard: ClipboardController) {
        guard AppController.offscreen else {
            return log("debug clipboard: -debugClipboardCopy needs -debugOffscreen YES (its private pasteboard)")
        }
        let board = clipboard.pasteboard
        var remaining = kinds
        func next() {
            guard !remaining.isEmpty else {
                return logStore(clipboard, after: 1.5, "after copies") {
                    if UserDefaults.standard.bool(forKey: "debugQuit") { NSApp.terminate(nil) }
                }
            }
            let kind = remaining.removeFirst()
            clipboard.watcher.sourceOverride = UserDefaults.standard.string(forKey: "debugClipboardSource")
            log("debug clipboard: copying \(kind)")
            switch kind {
            case "text", "again":
                board.clearContents()
                board.setString("Quarterly invoice summary for the team", forType: .string)
            case "link":
                board.clearContents()
                board.setString("https://example.com/report?id=7", forType: .string)
            case "image":
                board.clearContents()
                if let png = samplePicture("Copied picture")?.pngData { board.setData(png, forType: .png) }
            case "files":
                let file = clipboard.store.directory.appendingPathComponent("debug-files/Copied file.txt")
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? Data("sample".utf8).write(to: file)
                board.clearContents()
                board.writeObjects([file as NSURL])
            case "concealed", "transient":
                board.clearContents()
                let marker = NSPasteboard.PasteboardType("org.nspasteboard.\(kind == "concealed" ? "Concealed" : "Transient")Type")
                board.declareTypes([.string, marker], owner: nil)
                board.setString("hunter2-not-a-real-secret", forType: .string)
                board.setData(Data(), forType: marker)
            case "excluded":
                clipboard.watcher.sourceOverride = "com.1password.1password"
                board.clearContents()
                board.setString("copied while 1Password was in front", forType: .string)
            case "own":
                Task {
                    if let found = await clipboard.store.run({ try $0.list(limit: 1).first }), let newest = found {
                        clipboard.copy(newest)
                    }
                }
            default:
                log("debug clipboard: unknown copy \(kind)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { next() }
        }
        next()
    }

    static func logStore(_ clipboard: ClipboardController, after seconds: Double, _ what: String,
                         then: @escaping () -> Void = {}) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            Task {
                let clips = await clipboard.store.run { try $0.list(limit: 500) } ?? []
                log("debug clipboard: \(what): \(clips.count) items: "
                    + clips.map { "\($0.kind.rawValue)\($0.pinned ? "*" : "")×\($0.copyCount)" }.joined(separator: " "))
                then()
            }
        }
    }

    // MARK: Actions

    static func actions(_ list: [String], _ clipboard: ClipboardController) async {
        func count() async -> Int { await clipboard.store.run { try $0.count() } ?? -1 }
        func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
        log("debug clipboard: actions start with \(await count()) items")
        for action in list {
            let clips = await clipboard.store.run { try $0.list(limit: 500) } ?? []
            switch action {
            case "copy":
                if let first = clips.first { clipboard.copy(first) }
            case "pin":
                if let clip = clips.first(where: { !$0.pinned }) { clipboard.setPinned(clip, true) }
            case "delete":
                if let clip = clips.first(where: { $0.kind == .files && !ClipboardController.isMissing($0) }) {
                    clipboard.delete(clip)
                    await settle()
                    log("debug clipboard: deleted a file item; its files still there: "
                        + "\(clip.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })")
                }
            case "backspace", "backspaceHeld", "cmdBackspace", "cmdBackspaceHeld":
                // The window's key handling with the query empty: a held key sends repeats after the first press.
                clipboard.reload()
                await settle()
                let held = action.hasSuffix("Held")
                for repeated in held ? [false, true, true, true] : [false] {
                    guard let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: action.hasPrefix("cmd") ? .command : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                        characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: repeated, keyCode: 51)
                    else { continue }
                    _ = clipboard.window.handle(event)
                    await settle()
                }
            case "keys":
                guard AppController.offscreen else { continue }
                clipboard.show()
                await settle()
                func key(_ code: UInt16, _ text: String = "", command: Bool = false) -> Bool {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: command ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                        isARepeat: false, keyCode: code) else { return false }
                    return clipboard.window.handle(event)
                }
                let first = clipboard.selection
                let down = key(125) && clipboard.selection != first
                let up = key(126) && clipboard.selection == first
                let copied = key(8, "c", command: true)
                let wasPinned = clipboard.selected?.pinned
                let pinHandled = key(35, "p", command: true)
                await settle()
                let pinned = pinHandled && clipboard.selected?.pinned != wasPinned
                let pasted = key(36)
                log("debug clipboard: keys down=\(down) up=\(up) copy=\(copied) pin=\(pinned) paste=\(pasted) "
                    + "hint=\(String(describing: clipboard.hint))")
                let escaped = key(53)
                log("debug clipboard: Escape handled=\(escaped), hint dismissed=\(clipboard.hint == nil)")
            case "drag":
                guard AppController.offscreen else { continue }
                let board = NSPasteboard.withUniqueName()
                for clip in clips {
                    let items = ClipDragView.dragItems(clip, thumbnail: clipboard.thumbnail(clip))
                    board.clearContents()
                    let wrote = !items.isEmpty && board.writeObjects(items.map(\.writer))
                    log("debug clipboard: drag \(clip.kind.rawValue) missing=\(ClipboardController.isMissing(clip)) "
                        + "items=\(items.count) wrote=\(wrote) types=\(board.types?.map(\.rawValue).joined(separator: ",") ?? "")")
                }
                board.releaseGlobally()
            case "privacy":
                if AppController.offscreen { clipboard.openPrivacySettings() }
            case "clear": clipboard.clearHistory(includePinned: false)
            case "clearAll": clipboard.clearHistory(includePinned: true)
            default: log("debug clipboard: unknown action \(action)")
            }
            await settle()
            let images = (try? FileManager.default.contentsOfDirectory(
                atPath: clipboard.store.directory.appendingPathComponent("images").path))?.count ?? 0
            log("debug clipboard: after \(action): \(await count()) items, \(images) image folders")
        }
        if UserDefaults.standard.bool(forKey: "debugQuit") { NSApp.terminate(nil) }
    }

    // MARK: Item menus

    /// Runs a menu item as a click would.
    private static func perform(_ item: NSMenuItem?) {
        guard let item, item.isEnabled, let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    static func itemMenus(_ clipboard: ClipboardController) async {
        let clips = await clipboard.store.run { try $0.list(limit: 500) } ?? []
        let kinds: [ClipKind] = [.text, .link, .image, .files]
        let picked = kinds.compactMap { kind in
            clips.first { $0.kind == kind && !ClipboardController.isMissing($0) }
        }
        for clip in picked {
            let titles = ClipMenu.make(clip, clipboard: clipboard).items.map(\.title).filter { !$0.isEmpty }
            log("debug clipboard: \(clip.kind.rawValue) item menu: \(titles.joined(separator: " | "))")
        }
        let shelf = clipboard.app.shelf!
        for clip in picked {
            perform(ClipMenu.make(clip, clipboard: clipboard).items.first { $0.title == "Add to Shelf" })
            try? await Task.sleep(for: .milliseconds(500))
        }
        log("debug clipboard: shelf holds \(shelf.entries.count) items: "
            + shelf.entries.map { "\($0.item.kind.rawValue)\($0.fileURL?.pathExtension.isEmpty == false ? "(.\($0.fileURL!.pathExtension))" : "")" }
                .joined(separator: " "))
        let ai = clipboard.app.ai!
        let summarize = picked.filter { [.text, .image, .link].contains($0.kind) }
        for clip in summarize {
            let menu = ClipMenu.make(clip, clipboard: clipboard).items
            guard let item = menu.first(where: { $0.title == "Summarize" }) else {
                log("debug clipboard: no Summarize for a \(clip.kind.rawValue) item (AI \(ai.isOn ? "on" : "off"))")
                if let disabled = menu.first(where: { $0.title.hasPrefix("Summarize") && !$0.isEnabled }) {
                    // What a caller that skips the menu gets: AIActions refuses too, and no model is asked.
                    let result = await ai.actions.summarize(clip: clip, title: ClipboardController.summaryTitle(clip))
                    let answer = switch result {
                    case .failure(let failure): "refused: \(failure.description)"
                    case .success: "summarized"
                    }
                    log("debug clipboard: \(disabled.title) disabled (\(disabled.toolTip ?? "")); AIActions "
                        + "\(answer); fake model requests so far: \((ai.debugProvider as? FakeLLM)?.requests.count ?? 0)")
                }
                continue
            }
            perform(item)
            let model = ClipSummaryWindowController.shared!.model
            while model.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            let answer = switch model.phase {
            case .failed(let why): "failed: \(why)"
            default: model.summary.map { $0.noText ? "no text, model asked: no" : "\($0.parts) part(s) by \($0.provider ?? "?")" }
                ?? "nothing"
            }
            log("debug clipboard: summarize \(clip.kind.rawValue): \(answer); fake model requests so far: "
                + "\((ai.debugProvider as? FakeLLM)?.requests.count ?? 0)")
        }
        if UserDefaults.standard.bool(forKey: "debugQuit") { NSApp.terminate(nil) }
    }

    // MARK: A fake model

    /// Words about paying, meetings and lunch each share one meaning; any other word is its own. Enough to show an
    /// item found by meaning that no word of the query matches.
    static func fakeEmbed(_ texts: [String], _ query: Bool) async -> [[Float]]? {
        let concepts: [Int: Set<String>] = [
            0: ["bill", "paid", "pay", "payment", "due", "invoice", "owe"],
            1: ["meeting", "call", "moved"],
            2: ["lunch", "noon", "food"],
        ]
        return texts.map { text in
            var vector = [Float](repeating: 0, count: ClipStore.vectorDimension)
            vector[vector.count - 1] = 0.001
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let word = String(word)
                let index = concepts.first { $0.value.contains(word) }?.key
                    ?? 10 + Int(word.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value } % 700)
                vector[index] += 1
            }
            return vector
        }
    }
}

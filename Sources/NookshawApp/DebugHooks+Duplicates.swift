import AppKit
import NookshawKit
import SQLite3

/// -debugDuplicates fixture|empty|scan   open the Duplicates window, scan, and snapshot it once the scan ends (to
///                             -debugSnapshot; -debugQuit YES quits after). fixture (YES too): sample pictures made in
///                             the fixture folder, with exact copies, a look-alike pair and a lone picture, put in a
///                             small index of their own beside them with hand-made vectors, and scanned by the real
///                             scanner; empty: a scan that finds nothing; scan: a real scan of the run's index
///                             (-indexDir) over its -roots
/// -debugWindow duplicates     the same through -debugWindow (its snapshot, -debugCloseWindow, -debugQuit); the
///                             content is -debugDuplicates' (fixture when not given)
/// -debugWindow duplicates:confirm   then snapshot the Move to Trash confirmation for what's ticked (nothing moves)
/// -debugDuplicatesBlocker REASON   tell the scan the power rules say REASON as it starts, through
///                             `AppController.powerChanged` as a real change would, and after
///                             -debugDuplicatesBlockerFor S seconds (default 2) say what they really say now; with
///                             -debugDuplicatesCancel YES, cancel the waiting scan then instead
/// -debugDuplicatesWhileWaiting YES   snapshot the window while the scan waits for the power rules
/// -duplicatesDebugDirectory DIR    the fixture folder; else <-indexDir>/debug-duplicates. Without either the fixture
///                             isn't made (it must never land in the real Application Support folder).
/// -debugDuplicatesSelection none|all   adjust ticks after scanning, for zero-selection and keep-one checks (applied
///                             as the window is drawn, so not on the duplicates:confirm page)
/// -debugDuplicatesClickFolder YES   after drawing, click then double-click each row's folder-name line with real
///                             events through the window, logging what each hit, the focus and the open (dry: no
///                             file opens)
/// Settings for a run: -duplicatesThreshold 0.95, -duplicatesPreferredFolders a:b.
extension DebugHooks {
    static let duplicates = FeatureDebugHooks(
        drivesUI: ["debugDuplicates"],
        windows: ["duplicates": { parts, app in
            let page = DebugDuplicates.open(app)
            guard parts.count > 1, parts[1] == "confirm" else { return page }
            let duplicates = app.duplicates!
            return DebugWindowPage(loaded: page.loaded, draw: { url in
                let panel = Confirm.makePanel(DuplicatesController.trashConfirmation(
                    count: duplicates.selected.count, bytes: duplicates.selectedBytes))
                try Snapshot.write(panel, to: url)
                log("debug duplicates: confirmation drawn, nothing moved")
            }, close: page.close)
        }],
        run: { app in
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "debugDuplicates") != nil, defaults.string(forKey: "debugWindow") == nil
            else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let page = DebugDuplicates.open(app)
                waitUntil(page.loaded, deadline: Date().addingTimeInterval(60)) {
                    whenPicturesSettle {
                        save("duplicates", page.draw, to: snapshotPath())
                        if defaults.bool(forKey: "debugCloseWindow") { page.close() }
                        if defaults.bool(forKey: "debugQuit") { NSApp.terminate(nil) }
                    }
                }
            }
        })
}

/// The `-debugDuplicates` runs: what the window scans, and the fake power change.
enum DebugDuplicates {
    static func open(_ app: AppController) -> DebugWindowPage {
        let duplicates = app.duplicates!
        let mode = UserDefaults.standard.string(forKey: "debugDuplicates") ?? "fixture"
        duplicates.show()
        switch mode {
        case "scan":
            break
        case "empty":
            var report = DuplicateReport()
            report.candidateCount = 128
            duplicates.debugReport = report
            // Nothing is read: the folder only names the scope.
            if duplicates.scopeFolders.isEmpty { duplicates.folder = NSHomeDirectory() + "/Pictures" }
        default:
            guard let folder = fixture() else {
                log("debug duplicates: no fixture without -duplicatesDebugDirectory or -indexDir")
                return DebugWindowPage(loaded: { true }, draw: { try duplicates.snapshot(to: $0) })
            }
            duplicates.debugIndex = folder.appendingPathComponent("index")
            duplicates.folder = folder.appendingPathComponent("files").path
        }
        holdPower(app)
        duplicates.scan()
        // -debugDuplicatesWhileWaiting YES: draw the window as it waits, not once it's done.
        let whileWaiting = UserDefaults.standard.bool(forKey: "debugDuplicatesWhileWaiting")
        return DebugWindowPage(loaded: {
            !duplicates.isScanning || whileWaiting && duplicates.progress?.phase == .waiting
        }, draw: { url in
            if let report = duplicates.report {
                let alikeIDs = Set(report.groups.filter { $0.kind == .lookAlike }.flatMap { $0.members.map(\.id) })
                log("debug duplicates: look-alikes initially ticked=\(duplicates.selected.intersection(alikeIDs).count)")
                switch UserDefaults.standard.string(forKey: "debugDuplicatesSelection") {
                case "none": duplicates.selected = []
                case "all": duplicates.selected = Set(report.groups.flatMap { $0.members.map(\.id) })
                default: break
                }
                let exact = report.groups.filter { $0.kind == .exact }.count
                let summary = DuplicateSummary.text(ticked: duplicates.selected.count, bytes: duplicates.selectedBytes,
                                                    exactGroups: exact, lookAlikeGroups: report.groups.count - exact)
                log("debug duplicates: \(summary); canMove=\(duplicates.canMoveToTrash)")
                log("debug duplicates: " + report.groups.map { group in
                    "\(group.kind.rawValue)[" + group.members.map { member in
                        let name = URL(fileURLWithPath: member.path).lastPathComponent
                        return (member.id == group.keepID ? "keep " : "")
                            + (duplicates.selected.contains(member.id) ? "✓" : "") + name
                    }.joined(separator: ", ") + "]"
                }.joined(separator: " "))
            }
            try duplicates.snapshot(to: url)
            if UserDefaults.standard.bool(forKey: "debugDuplicatesClickFolder") { clickFolderLines(duplicates) }
        }, close: { duplicates.close() })
    }

    /// `-debugDuplicatesClickFolder`: the folder-name line must pass clicks to the row's FileDragView like the rest
    /// of the row, so click-focus, double-click open, drag-out and the right-click menu work there too.
    private static func clickFolderLines(_ duplicates: DuplicatesController) {
        func dragViews(in view: NSView) -> [FileDragView] {
            (view as? FileDragView).map { [$0] } ?? view.subviews.flatMap(dragViews)
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView.map(dragViews)?.isEmpty == false }),
              let content = window.contentView else { return log("debug duplicates: no rows to click") }
        for row in dragViews(in: content) {
            guard let path = row.url?.path else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            // On the folder's name: past the tick, the 48pt thumbnail and the folder icon, on the line under the name.
            let local = NSPoint(x: row.bounds.minX + 130, y: row.bounds.midY + (row.isFlipped ? 10 : -10))
            let point = row.convert(local, to: nil)
            let hit = content.superview?.hitTest(content.superview!.convert(point, from: nil))
            let realOpen = row.onOpen
            var opened = false
            row.onOpen = { opened = true }
            duplicates.focused = nil
            for clicks in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 0, clickCount: clicks, pressure: 1) {
                        window.sendEvent(event)
                    }
                }
            }
            row.onOpen = realOpen
            let focused = duplicates.report?.groups.flatMap(\.members).first { $0.id == duplicates.focused }?.path
            log("debug duplicates: folder line of \(name) hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing"); "
                + "focused=\(focused == path); open (dry)=\(opened)")
        }
    }

    /// `-debugDuplicatesBlocker`: a power change that says wait, then the real state (or a cancel) a little later.
    private static func holdPower(_ app: AppController) {
        let defaults = UserDefaults.standard
        guard let reason = defaults.string(forKey: "debugDuplicatesBlocker"), !reason.isEmpty else { return }
        log("debug duplicates: power says wait (\(reason))")
        app.powerChanged.forEach { $0(reason) }
        let after = defaults.object(forKey: "debugDuplicatesBlockerFor") == nil
            ? 2 : defaults.double(forKey: "debugDuplicatesBlockerFor")
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            if defaults.bool(forKey: "debugDuplicatesCancel") {
                log("debug duplicates: cancelling while \(app.duplicates.progress?.phase.rawValue ?? "?")")
                app.duplicates.cancel()
            }
            let now = PowerPolicy.backfillBlocker(indexOnBattery: app.model.settings.indexOnBattery)
            log("debug duplicates: power back to \(now ?? "may run")")
            app.powerChanged.forEach { $0(now) }
        }
    }

    /// The fixture folder: files/ with the sample pictures, index/ with their rows and vectors. Made again each run
    /// (files overwritten, rows replaced), so a run never depends on what the last one left.
    static func fixture() -> URL? {
        let defaults = UserDefaults.standard
        guard let folder = defaults.string(forKey: "duplicatesDebugDirectory").map(AppSettings.folderURL)
                ?? defaults.string(forKey: "indexDir").map({ AppSettings.folderURL($0).appendingPathComponent("debug-duplicates") })
        else { return nil }
        let files = folder.appendingPathComponent("files")
        let beach = picture(hue: 0.55, side: 256), sunset = picture(hue: 0.05, side: 256)
        let sunsetSmall = picture(hue: 0.05, side: 128), forest = picture(hue: 0.33, side: 256)
        // Hand-made vectors: the sunsets 0.97 alike (a look-alike at 0.95), the forest far from both, and the beach
        // copies identical (exact copies win, so they show once).
        let sun = unit(seed: 1), sea = unit(seed: 2), trees = unit(seed: 3)
        let samples: [(String, Data, FileKind, [Float])] = [
            ("Photos/beach.png", beach, .image, sea),
            ("Downloads/beach copy.png", beach, .image, sea),
            ("Desktop/beach (1).png", beach, .image, sea),
            ("Photos/sunset.png", sunset, .image, sun),
            ("Photos/sunset small.png", sunsetSmall, .image, mix(sun, unit(seed: 4), similarity: 0.97)),
            ("Photos/forest.png", forest, .image, trees),
        ]
        do {
            for (index, sample) in samples.enumerated() {
                let url = files.appendingPathComponent(sample.0)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try sample.1.write(to: url)
                // Oldest first, so the suggested keep is the first of each group.
                let now = defaults.string(forKey: "debugNow").flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
                let date = now.addingTimeInterval(-Double(samples.count - index) * 86_400)
                try FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path)
            }
            let index = folder.appendingPathComponent("index")
            _ = try IndexStore(directory: index)   // the schema
            try write(samples.map { (files.appendingPathComponent($0.0).path, $0.2, $0.3) },
                      to: index.appendingPathComponent(IndexStore.mainFile))
            log("debug duplicates: fixture of \(samples.count) pictures in \(tildePath(files.path))")
            return folder
        } catch {
            log("debug duplicates: can't make the fixture: \(error)")
            return nil
        }
    }

    /// The fixture's rows, as the indexer would leave them: each file with its stat, and one image vector.
    private static func write(_ rows: [(path: String, kind: FileKind, vector: [Float])], to file: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "sqlite", code: 0, userInfo: [NSLocalizedDescriptionKey: "can't open \(file.path)"])
        }
        defer { sqlite3_close(db) }
        func run(_ sql: String, _ bind: (OpaquePointer) -> Void = { _ in }) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw NSError(domain: "sqlite", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
            defer { sqlite3_finalize(statement) }
            bind(statement)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw NSError(domain: "sqlite", code: 2, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        try run("DELETE FROM segments")
        try run("DELETE FROM files")
        for row in rows {
            var info = stat()
            guard lstat(row.path, &info) == 0 else { continue }
            try run("INSERT INTO files(path, kind, size, mtime, inode, device, state) VALUES(?, ?, ?, ?, ?, ?, 'done')") {
                sqlite3_bind_text($0, 1, row.path, -1, transient)
                sqlite3_bind_text($0, 2, row.kind.rawValue, -1, transient)
                sqlite3_bind_int64($0, 3, Int64(info.st_size))
                sqlite3_bind_double($0, 4, Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
                sqlite3_bind_int64($0, 5, Int64(bitPattern: UInt64(info.st_ino)))
                sqlite3_bind_int64($0, 6, Int64(info.st_dev))
            }
            let id = sqlite3_last_insert_rowid(db)
            let halves = row.vector.map { Float16($0) }.withUnsafeBufferPointer { Data(buffer: $0) }
            try run("INSERT INTO segments(file, kind, modality, vec) VALUES(?, 'image', 'image', ?)") { statement in
                sqlite3_bind_int64(statement, 1, id)
                _ = halves.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(halves.count), transient) }
            }
        }
    }

    /// A 768-long unit vector, the same for the same seed.
    private static func unit(seed: UInt64) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        let raw = (0..<768).map { _ -> Float in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: state >> 11) % 2001 - 1000) / 1000
        }
        let norm = sqrt(raw.reduce(0) { $0 + $1 * $1 })
        return raw.map { $0 / norm }
    }

    /// A unit vector `similarity` alike to `base`: base plus some of `other`, made orthogonal to it first.
    private static func mix(_ base: [Float], _ other: [Float], similarity: Float) -> [Float] {
        let dot = zip(base, other).reduce(0) { $0 + $1.0 * $1.1 }
        let orthogonal = zip(other, base).map { $0 - dot * $1 }
        let norm = sqrt(orthogonal.reduce(0) { $0 + $1 * $1 })
        let side = sqrt(1 - similarity * similarity)
        return zip(base, orthogonal).map { similarity * $0 + side * $1 / norm }
    }

    /// A gradient picture, so the thumbnails show something.
    private static func picture(hue: CGFloat, side: Int) -> Data {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSGradient(starting: NSColor(hue: hue, saturation: 0.7, brightness: 0.95, alpha: 1),
                       ending: NSColor(hue: hue + 0.08, saturation: 0.9, brightness: 0.45, alpha: 1))?
                .draw(in: rect, angle: -60)
            NSColor.white.withAlphaComponent(0.8).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.width * 0.55, y: rect.height * 0.55,
                                        width: rect.width * 0.25, height: rect.height * 0.25)).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}

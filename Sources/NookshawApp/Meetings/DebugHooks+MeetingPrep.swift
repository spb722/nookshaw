import AppKit
import NookshawKit

/// Meeting reminders, the countdown and prep (with -debugMeetings fixtures, -debugNow and -debugOffscreen YES, so no
/// notification is posted and no permission is asked; offscreen they're logged instead):
/// -debugRemind <id>               1.5 s after launch, remind of fixture event <id> (its id or occurrence id) through
///                                 the delivery path: the ledger is checked and written, and the content is logged
/// -debugRemindResponse join|open  then act as if the reminder was clicked: Join (a dry run) or its body (the details
///                                 open and prep runs)
/// -debugRemindSteps "off;on;countdownOn;countdownOff"   from 2.5 s after launch, one step every 0.5 s: turn reminders
///                                 or the countdown off or on as the Settings toggles do
/// -debugPrep <id>                 open fixture event <id>'s details once the index is open, which runs its prep;
///                                 with -debugSnapshot, draw the window when the results are in
/// -debugPrepText "<text>"         then search for <text> instead, as if typed into the field and confirmed
///                                 (<snapshot>-edited.png)
/// -debugPrepThenQuery "<text>"    then type <text> into the search panel and log its results, to show prep left the
///                                 panel's typing alone
/// -debugPrepMenuClick "<words>"  after -debugPrepMenuClickAfter S seconds (default 3), click the menu's Meetings item
///                                 whose title has <words>, as the user would (a meeting without a link opens its
///                                 details; with -debugSnapshot, <snapshot>-menu.png once prep is done)
/// -debugNotificationAuth allowed|blocked|notAsked   the permission a debug run pretends to have (Settings' blocked row)
/// -debugCountdown <png>           draw the menu-bar item: <png>-on (the fixture's countdown), -indexing, -paused,
///                                 -update (StatusMenu's icon changing under it), -long (a long title), -off
/// -debugWindow meeting:<id>       open fixture event <id>'s details and snapshot them, like -debugPrep
/// Settings for a run: -meetingRemindersOn YES, -meetingReminderLead 60, -meetingCountdownOn YES,
/// -meetingCountdownWindow 15, -meetingPrepAttendees YES.
extension DebugHooks {
    static let meetingPrep = FeatureDebugHooks(
        drivesUI: ["debugRemind", "debugPrep", "debugCountdown", "debugRemindSteps", "debugPrepMenuClick"],
        windows: ["meeting": { parts, app in
            let prep = app.meetingPrep!
            if let event = DebugMeetingPrep.event(parts.dropFirst().joined(separator: ":"), app) {
                prep.openDetails(event, from: "debug")
            }
            return DebugWindowPage(loaded: { DebugMeetingPrep.settled(prep) },
                                   draw: { try prep.details.snapshot(to: $0) }, close: { prep.details.close() })
        }],
        run: { app in
            let defaults = UserDefaults.standard
            if let id = defaults.string(forKey: "debugRemind") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { DebugMeetingPrep.remind(id, app) }
            }
            if let steps = defaults.string(forKey: "debugRemindSteps") {
                DebugMeetingPrep.run(steps.split(separator: ";").map(String.init), app.meetingPrep, after: 2.5)
            }
            if let id = defaults.string(forKey: "debugPrep") {
                DebugMeetingPrep.prep(id, app)
            }
            if let words = defaults.string(forKey: "debugPrepMenuClick") {
                let after = defaults.object(forKey: "debugPrepMenuClickAfter") == nil
                    ? 3 : defaults.double(forKey: "debugPrepMenuClickAfter")
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { DebugMeetingPrep.menuClick(words, app) }
            }
            if let path = defaults.string(forKey: "debugCountdown") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    DebugMeetingPrep.countdown(app, to: (path as NSString).expandingTildeInPath)
                }
            }
        })
}

enum DebugMeetingPrep {
    /// A fixture event by id or occurrence id (real meetings are never used by these hooks).
    static func event(_ id: String, _ app: AppController) -> CalendarEvent? {
        guard UserDefaults.standard.string(forKey: "debugMeetings") != nil else {
            log("debug prep: needs -debugMeetings (real meetings are never used)")
            return nil
        }
        let found = app.meetings.source.events.first { $0.id == id || $0.occurrenceID == id }
        if found == nil { log("debug prep: no fixture event \(id)") }
        return found
    }

    static func settled(_ prep: MeetingPrepController) -> Bool {
        guard let current = prep.details.current else { return false }
        return current.finished > 0 && current.phase != .searching
    }

    static func remind(_ id: String, _ app: AppController) {
        guard let event = event(id, app) else { return }
        let prep = app.meetingPrep!
        prep.remind(ReminderCandidate(event: event))
        guard let response = UserDefaults.standard.string(forKey: "debugRemindResponse") else { return }
        MeetingJoin.dryRun = true
        Opener.dryRun = true
        log("debug remind: clicking \(response == "join" ? "Join" : "the reminder")")
        prep.respond(to: event.occurrenceID, join: response == "join")
        if response != "join" { whenPrepped(prep) { snapshotDetails(prep, suffix: "reminder") } }
    }

    static func menuClick(_ words: String, _ app: AppController) {
        guard let item = app.meetings.menuItems().first(where: { $0.title.contains(words) }) else {
            return log("debug prep: no Meetings menu item with “\(words)”")
        }
        log("debug prep: clicking menu item “\(item.title)”")
        app.statusMenu.performItem(titled: item.title)
        whenPrepped(app.meetingPrep) { snapshotDetails(app.meetingPrep, suffix: "menu") }
    }

    static func run(_ steps: [String], _ prep: MeetingPrepController, after delay: Double) {
        guard let step = steps.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            log("debug remind: step \(step)")
            switch step {
            case "off", "on": prep.update { $0.remindersOn = step == "on" }
            case "countdownOff", "countdownOn": prep.update { $0.countdownOn = step == "countdownOn" }
            default: log("debug remind: unknown step \(step)")
            }
            run(Array(steps.dropFirst()), prep, after: 0.5)
        }
    }

    /// Waits for the index to open (the engine's first status), then opens the details.
    static func prep(_ id: String, _ app: AppController) {
        DebugHooks.waitUntil({ app.model.status.activity != .starting || app.model.status.searchable > 0 },
                             deadline: Date() + 15) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let event = event(id, app) else { return }
                let prep = app.meetingPrep!
                prep.openDetails(event, from: "debug")
                whenPrepped(prep) {
                    snapshotDetails(prep, suffix: nil)
                    log("debug prep: \(prep.details.current.map(describe) ?? "closed")")
                    edited(prep) { thenQuery(app) }
                }
            }
        }
    }

    private static func edited(_ prep: MeetingPrepController, then done: @escaping () -> Void) {
        guard let text = UserDefaults.standard.string(forKey: "debugPrepText"), let current = prep.details.current
        else { return done() }
        let before = current.finished
        current.text = text
        current.run()
        DebugHooks.waitUntil({ current.finished > before && current.phase != .searching }, deadline: Date() + 30) {
            DebugHooks.whenPicturesSettle {
                DebugHooks.save("meeting details (edited)", { try prep.details.snapshot(to: $0) },
                                to: DebugHooks.snapshotPath("edited"))
                log("debug prep: edited: \(describe(current)); the event's notes are unchanged: "
                    + "\(prep.meetings.event(occurrenceID: current.event.occurrenceID)?.notes == current.event.notes)")
                done()
            }
        }
    }

    private static func thenQuery(_ app: AppController) {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: "debugPrepThenQuery") {
            log("debug prep: typing “\(text)” into the panel")
            app.panel.show()
            app.panel.query = text
        }
        if defaults.bool(forKey: "debugQuit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
        }
    }

    private static func whenPrepped(_ prep: MeetingPrepController, then body: @escaping () -> Void) {
        DebugHooks.waitUntil({ settled(prep) }, deadline: Date() + 30) { DebugHooks.whenPicturesSettle(body) }
    }

    private static func snapshotDetails(_ prep: MeetingPrepController, suffix: String?) {
        DebugHooks.save("meeting details", { try prep.details.snapshot(to: $0) }, to: DebugHooks.snapshotPath(suffix))
    }

    private static func describe(_ prep: MeetingPrep) -> String {
        "searched “\(prep.searched)”, \(prep.phase), \(prep.rows.count) rows"
            + (prep.rows.isEmpty ? "" : ": " + prep.rows.prefix(5).map(\.name).joined(separator: ", "))
    }

    /// The menu-bar item as it shows, with the countdown and with StatusMenu's icon states changing under it.
    static func countdown(_ app: AppController, to path: String) {
        let prep = app.meetingPrep!
        let model = app.model
        let base = (path as NSString).deletingPathExtension
        func shot(_ name: String) {
            guard let button = app.statusMenu.button else { return log("debug countdown: no status item") }
            log("debug countdown: \(name): title “\(button.title.trimmingCharacters(in: .whitespaces))”")
            let appearance = NSApp.effectiveAppearance
            let icon = StatusIcon.image(progress: model.progress, paused: model.status.paused,
                                        update: model.updateAvailable != nil, appearance: appearance)
            DebugHooks.save("menu-bar item (\(name))", {
                try drawStatusButton(button, icon: icon, appearance: appearance, to: $0)
            }, to: URL(fileURLWithPath: "\(base)-\(name).png"))
        }
        let saved = (model.status, model.updateAvailable)
        let steps: [(String, () -> Void)] = [
            ("on", { prep.replan("debug countdown") }),
            ("indexing", { model.status.activity = .indexing(done: 42, total: 100) }),
            ("paused", { model.status.activity = .idle; model.status.paused = true; model.status.pending = 3 }),
            ("update", { model.updateAvailable = "9.9" }),
            ("long", { prep.showCountdown(title: "Quarterly planning with the whole design team",
                                          start: Date() + 290, now: Date()) }),
            ("off", { prep.update { $0.countdownOn = false } }),
        ]
        func step(_ index: Int) {
            guard index < steps.count else {
                model.status = saved.0
                model.updateAvailable = saved.1
                if UserDefaults.standard.bool(forKey: "debugQuit") { NSApp.terminate(nil) }
                return
            }
            model.status = saved.0
            model.updateAvailable = nil
            steps[index].1()
            // StatusMenu redraws its icon on the next turn after the model changes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                shot(steps[index].0)
                step(index + 1)
            }
        }
        step(0)
    }

    /// The status item's button as the menu bar shows it, on a plain bar-coloured strip.
    private static func drawStatusButton(_ button: NSStatusBarButton, icon: NSImage,
                                         appearance: NSAppearance, to url: URL) throws {
        let size = NSSize(width: max(button.intrinsicContentSize.width, button.bounds.width), height: 24)
        // A detached copy follows the run's appearance, without changing the live menu bar's button or its icon.
        let drawingButton = NSButton(frame: NSRect(origin: .zero, size: button.bounds.size))
        drawingButton.isBordered = false
        drawingButton.appearance = appearance
        drawingButton.attributedTitle = button.attributedTitle
        drawingButton.image = icon
        drawingButton.imagePosition = button.imagePosition
        drawingButton.imageScaling = button.imageScaling
        // A button in a window that isn't key dims a template image; the real menu bar draws it at full label strength.
        if icon.isTemplate { drawingButton.contentTintColor = .labelColor }
        let window = NSWindow(contentRect: drawingButton.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = drawingButton
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let image = NSImage(size: size, flipped: true) { rect in
            appearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                drawingButton.cell?.draw(withFrame: NSRect(x: 0, y: (rect.height - drawingButton.bounds.height) / 2,
                                                          width: drawingButton.bounds.width,
                                                          height: drawingButton.bounds.height), in: drawingButton)
            }
            return true
        }
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

import AppKit

/// The keyboard lock's hooks. None of them can make the real event tap: they all need -debugOffscreen YES, and
/// `KeyboardLockTap.allowed` refuses the tap in any run with a debug hook or `-debug…` argument (or offscreen, or on a
/// dev defaults suite), whichever path starts the lock.
///
/// -debugLockSimulate "esc,esc,x,esc"   start a lock on a simulated block (no tap) and feed it these events, a fifth
///                             of a second apart on a made-up clock, logging each state change and why it unlocked.
///                             Events: esc, esc-repeat (held Esc), a letter (a, s, d, f, x, q, space, return, tab, cmd),
///                             media (volume up), disabled (macOS turns the tap off; turning it back on works),
///                             disabled-fail (it doesn't), off-silent (the block goes off with no event; the next
///                             second's check turns it back on), off-silent-fail (it can't), wait:S (S seconds pass), button (the overlay's Unlock),
///                             menu (the menu's Unlock Keyboard), sleep, displaySleep, sessionResigned (posted in the
///                             app only), screenLocked (posted to the observer on a private center: never
///                             broadcast), lock (start another lock
///                             from the menu), hotkey (press the lock shortcut through the Carbon handler),
///                             guide-denied / guide-granted (Try Again with simulated permission).
///                             A first event of fail-start makes the block fail to start; a first event of lock or
///                             hotkey starts the lock that way instead of directly.
/// -debugLockOverlay <png>     draw the overlay with two Esc dots filled and 1:42 left into <png>-normal.png and
///                             <png>-black.png
/// -debugLockGuide <png>       draw the Accessibility guide into <png>
/// -debugLockGuideExpanded YES expand the guide's limits disclosure before drawing it.
/// -debugLockSecureInput YES   show the secure-input warning in the overlay snapshots.
/// -debugLockSimulateSnapshots <dir> draw the live overlay state after each simulated event while locked.
/// Settings for a run: -keyboardLockBlackScreen YES, -keyboardLockTimeout S, -hotkey.keyboardLock ctrl+opt+cmd+f10.
/// -debugWindow settings:keyboardLock snapshots the Settings tab.
extension DebugHooks {
    static let keyboardLock = FeatureDebugHooks(
        drivesUI: ["debugLockSimulate", "debugLockOverlay", "debugLockGuide"],
        run: { app in
            let defaults = UserDefaults.standard
            let keys = ["debugLockSimulate", "debugLockOverlay", "debugLockGuide"]
            guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
            guard AppController.offscreen else {
                return log("debug lock: the lock hooks need -debugOffscreen YES; nothing done")
            }
            if let path = defaults.string(forKey: "debugLockOverlay") {
                drawLockOverlay(to: path)
            }
            if let path = defaults.string(forKey: "debugLockGuide") {
                app.keyboardLock.showGuide()
                if defaults.bool(forKey: "debugLockGuideExpanded") { app.keyboardLock.guide?.debugExpandLimits() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    save("keyboard lock guide", { try app.keyboardLock.guide?.snapshot(to: $0) }, to: url(path))
                }
            }
            if let list = defaults.string(forKey: "debugLockSimulate") {
                DebugLock(app: app, events: list.split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }).start()
            }
        })

    private static func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private static func drawLockOverlay(to path: String) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return log("debug lock: no screen") }
        let base = (url(path).path as NSString).deletingPathExtension
        for black in [false, true] {
            let state = KeyboardLockOverlayState()
            state.remaining = 102
            state.escCount = 2
            state.blackScreen = black
            state.secureInputWarning = UserDefaults.standard.bool(forKey: "debugLockSecureInput")
            let panel = KeyboardLockOverlayPanel(state: state, screen: screen)
            save("keyboard lock overlay (\(black ? "black" : "normal"))", { try panel.snapshot(to: $0) },
                 to: URL(fileURLWithPath: base + (black ? "-black.png" : "-normal.png")))
            panel.close()
        }
    }
}

/// `-debugLockSimulate`: a lock on `SimulatedKeyboardBlocker` and a made-up clock, driven event by event.
private final class DebugLock {
    let app: AppController
    var events: [String]
    var clock = Date()
    var blocker: SimulatedKeyboardBlocker?
    var snapshotNumber = 0

    init(app: AppController, events: [String]) {
        self.app = app
        self.events = events
    }

    var lock: KeyboardLockController { app.keyboardLock }

    func start() {
        let failStart = events.first == "fail-start"
        if failStart { events.removeFirst() }
        lock.now = { [unowned self] in clock }
        lock.screenLockCenter = NotificationCenter()
        lock.debugBlocker = { [unowned self] onEvent in
            let made = SimulatedKeyboardBlocker(onEvent: onEvent)
            if failStart { made.startFailure = "simulated: the block couldn't be made" }
            blocker = made
            return made
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            log("debug lock: menu before: \(menuTitle)")
            if !["lock", "hotkey", "guide-denied", "guide-granted"].contains(events.first) {
                lock.startLock()
                logState("start")
            }
            next()
        }
    }

    private var menuTitle: String {
        app.statusMenu.item(titled: "Unlock Keyboard") != nil ? "Unlock Keyboard"
            : app.statusMenu.item(titled: "Lock Keyboard for Cleaning") != nil ? "Lock Keyboard for Cleaning" : "none"
    }

    private func logState(_ event: String) {
        log("debug lock: \(event) → \(lock.state.rawValue), \(lock.overlay.escCount) of 5, "
            + "\(Int(lock.overlay.remaining.rounded(.up))) s left, overlays \(lock.overlayCount), menu \(menuTitle)")
        guard lock.isLocked, let path = UserDefaults.standard.string(forKey: "debugLockSimulateSnapshots"),
              let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        snapshotNumber += 1
        let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        let panel = KeyboardLockOverlayPanel(state: lock.overlay, screen: screen)
        defer { panel.close() }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = String(format: "%02d", snapshotNumber) + "-esc-\(lock.overlay.escCount).png"
            try panel.snapshot(to: directory.appendingPathComponent(name))
            log("debug lock: overlay snapshot \(name)")
        } catch {
            log("debug lock: overlay snapshot failed: \(error)")
        }
    }

    private func next() {
        guard !events.isEmpty else { return finish() }
        let event = events.removeFirst()
        clock += 0.2
        lock.tick()
        switch event {
        case "lock":
            app.statusMenu.performItem(titled: "Lock Keyboard for Cleaning")
        case "hotkey":
            if !app.hotkeys.simulatePress(.keyboardLock) { log("debug lock: no lock shortcut is registered") }
        case "guide-denied", "guide-granted":
            lock.showGuide()
            lock.guide?.debugTryAgain(accessGranted: event == "guide-granted")
            log("debug lock: guide after Try Again: \(lock.guide != nil ? "retained" : "closed")")
        case "menu":
            app.statusMenu.performItem(titled: "Unlock Keyboard")
        case "button":
            lock.overlay.unlock()
        case "sleep", "displaySleep", "sessionResigned":
            let name = ["sleep": NSWorkspace.willSleepNotification,
                        "displaySleep": NSWorkspace.screensDidSleepNotification,
                        "sessionResigned": NSWorkspace.sessionDidResignActiveNotification][event]!
            NSWorkspace.shared.notificationCenter.post(name: name, object: NSWorkspace.shared)
        case "screenLocked":
            lock.screenLockCenter.post(name: KeyboardLockController.screenIsLocked, object: nil)
        case "off-silent", "off-silent-fail":
            blocker?.reenableWorks = event == "off-silent"
            blocker?.goOffSilently()
            lock.tick()
            blocker?.reenableWorks = true
        case let wait where wait.hasPrefix("wait:"):
            clock += Double(wait.dropFirst(5)) ?? 0
            lock.tick()
        case "disabled-fail":
            blocker?.reenableWorks = false
            feed("disabled")
            blocker?.reenableWorks = true
        default:
            feed(event)
        }
        // The hotkey and menu items run on the next turn of the run loop.
        DispatchQueue.main.async { [self] in
            logState(event)
            next()
        }
    }

    private func feed(_ key: String) {
        guard let blocker, lock.isLocked else { return log("debug lock: \(key) while unlocked: goes to the apps") }
        guard let kind = blocker.feed(key) else { return log("debug lock: don't know \"\(key)\"") }
        log("debug lock: \(key) is \(kind)")
    }

    private func finish() {
        if lock.isLocked {
            log("debug lock: still locked after the events")
            lock.stop(reason: .debugEnd)
        }
        log("debug lock: done; real tap made: no (\(KeyboardLockTap.allowed ? "allowed?!" : "refused in this run"))")
    }
}

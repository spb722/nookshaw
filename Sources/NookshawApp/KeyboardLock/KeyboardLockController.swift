import AppKit
import ApplicationServices
import Carbon.HIToolbox
import NookshawKit
import Observation

/// The keyboard cleaning lock: blocks the keyboard (not the mouse) until Esc is pressed 5 times within 3 s, the
/// overlay's Unlock button is clicked, the timeout passes, or the Mac sleeps, locks or switches user.
///
/// While unlocked this holds nothing: no tap, no timer, no observer. `startLock()` makes them and every way out goes
/// through `stop(reason:)`, which takes them all down again. The menu and overlay say "locked" only once the block is
/// confirmed on (`state == .locked`).
@Observable
final class KeyboardLockController {
    enum State: String {
        case unlocked, starting, locked
    }

    enum StopReason: String {
        case escape, timeout, button, menu, sleep, displaySleep, sessionResigned, screenLocked, systemDisabled
        case debugEnd
    }

    private(set) var state = State.unlocked
    /// What the overlays show, refreshed each second and on each Esc.
    @ObservationIgnored let overlay = KeyboardLockOverlayState()

    @ObservationIgnored unowned let app: AppController
    @ObservationIgnored private var session: KeyboardLockSession?
    @ObservationIgnored private var blocker: (any KeyboardBlocker)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var overlays: [KeyboardLockOverlayPanel] = []
    @ObservationIgnored private var suspendedHotkeys = false
    /// When macOS turned the tap off lately: 3 within 10 s ends the lock.
    @ObservationIgnored private var disabledTimes: [Date] = []
    @ObservationIgnored private(set) var guide: KeyboardLockGuideController?
    /// The clock: `-debugLockSimulate` runs on a made-up one, so its timing doesn't depend on the Mac's speed.
    @ObservationIgnored var now: () -> Date = Date.init
    /// Where the screen-lock broadcast is heard. `-debugLockSimulate` swaps in a private center, so it can post the
    /// notification through the real observer without broadcasting a screen lock to every app.
    @ObservationIgnored var screenLockCenter: NotificationCenter = DistributedNotificationCenter.default()
    /// The app the user was in when the lock started: it gets the keyboard back after an unlock.
    @ObservationIgnored private var previousApp: NSRunningApplication?
    /// Debug runs only: the blocker the next lock uses instead of the real tap.
    @ObservationIgnored var debugBlocker: ((@escaping (KeyboardLockEvent) -> Void) -> any KeyboardBlocker)?

    init(app: AppController) {
        self.app = app
    }

    var isLocked: Bool { state == .locked }
    var guideOpen: Bool { guide?.isVisible == true }

    /// From the menu, the shortcut or (later) the terminal. Does nothing while a lock is starting or on, so pressing
    /// the shortcut again can't end one.
    func startLock() {
        guard state == .unlocked else { return }
        guard debugBlocker != nil || AXIsProcessTrusted() else {
            log("keyboard lock: no Accessibility access, showing the guide")
            return showGuide()
        }
        let settings = KeyboardLockSettings.load()
        state = .starting
        log("keyboard lock: starting (timeout \(Int(settings.timeout)) s, black screen \(settings.blackScreen ? "on" : "off"))")
        let blocker = debugBlocker?({ [weak self] in self?.received($0) })
            ?? KeyboardLockTap { [weak self] in self?.received($0) }
        if let problem = blocker.start() {
            state = .unlocked
            log("keyboard lock: couldn't start: \(problem)")
            return showFailure(problem)
        }
        guard blocker.isActive else {
            blocker.stop()
            state = .unlocked
            log("keyboard lock: couldn't start: the block isn't on")
            return showFailure("macOS didn't turn the keyboard block on")
        }
        self.blocker = blocker
        let start = now()
        session = KeyboardLockSession(startTime: start, timeout: settings.timeout)
        overlay.blackScreen = settings.blackScreen
        overlay.secureInputWarning = IsSecureEventInputEnabled()
        overlay.unlock = { [weak self] in self?.stop(reason: .button) }
        if overlay.secureInputWarning { log("keyboard lock: secure input is on in another app; its keys may get through") }
        disabledTimes = []
        refresh()
        if !app.hotkeys.isSuspended {
            app.hotkeys.suspend()   // the tap swallows their keys anyway; this way nothing can slip through
            suspendedHotkeys = true
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.2   // macOS may group its wakeups with others'
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = AppController.offscreen || front?.processIdentifier == getpid() ? nil : front
        observe()
        showOverlays()
        state = .locked
        log("keyboard lock: locked")
    }

    /// The menu's Unlock Keyboard.
    func stopLock() {
        stop(reason: .menu)
    }

    /// Every way out of a lock: takes down the block, the timer, the observers and the overlays, then logs why.
    func stop(reason: StopReason) {
        guard state != .unlocked else { return }
        log("keyboard lock: stopped: \(reason.rawValue)")
        blocker?.stop()
        blocker = nil
        timer?.invalidate()
        timer = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        for panel in overlays { panel.close() }
        overlays = []
        if suspendedHotkeys {
            app.hotkeys.resume()
            suspendedHotkeys = false
        }
        session = nil
        disabledTimes = []
        state = .unlocked
        log("keyboard lock: unlocked: \(reason.rawValue) (tap \(blocker == nil ? "none" : "kept"), "
            + "timer \(timer == nil ? "none" : "kept"), observers \(observers.count), overlays \(overlays.count), "
            + "hotkeys \(app.hotkeys.isSuspended ? "suspended" : "on"))")
        if reason == .systemDisabled { showStoppedNotice() }
        // Back to where the user was typing, unless the Mac is going to sleep or away, or a notice needs Nookshaw.
        let returning = [.escape, .timeout, .button, .menu, .debugEnd].contains(reason)
        if returning, let previousApp, !previousApp.isTerminated { previousApp.activate() }
        previousApp = nil
    }

    // MARK: While locked

    private func received(_ event: KeyboardLockEvent) {
        guard state == .locked else { return }
        switch event {
        case .escape: escapePressed()
        case .tapDisabled: tapDisabled()
        case .swallow, .pass: break
        }
    }

    private func escapePressed() {
        guard var session else { return }
        let outcome = session.escPressed(at: now())
        self.session = session
        refresh()
        log("keyboard lock: esc \(overlay.escCount) of \(KeyboardLockSession.requiredEscapePresses)")
        if case .unlock(let why) = outcome { stop(reason: why == .escape ? .escape : .timeout) }
    }

    func tick() {
        guard var session else { return }
        // macOS can stop a tap without telling it (Accessibility turned off mid-lock): never keep saying "locked".
        // Not counted as a disable, since the tap's own event for the same one may still be on its way.
        if blocker?.isActive == false {
            let back = blocker?.reenable() ?? false
            log("keyboard lock: the block went off without notice, " + (back ? "back on" : "can't turn it back on"))
            if !back { return stop(reason: .systemDisabled) }
        }
        let outcome = session.tick(at: now())
        self.session = session
        refresh()
        if case .unlock = outcome { stop(reason: .timeout) }
    }

    private func refresh() {
        guard let session else { return }
        let time = now()
        overlay.remaining = session.remaining(at: time)
        overlay.escCount = session.escCount(at: time)
    }

    /// macOS turned the tap off: back on at once, unless it can't be or it keeps happening (then the lock ends rather
    /// than half-blocking keys).
    private func tapDisabled() {
        let time = now()
        disabledTimes = disabledTimes.filter { time.timeIntervalSince($0) <= 10 } + [time]
        let back = blocker?.reenable() ?? false
        let givingUp = !back || disabledTimes.count >= 3
        log("keyboard lock: macOS turned the block off (\(disabledTimes.count) in 10 s), "
            + (!back ? "can't turn it back on" : givingUp ? "giving up" : "back on"))
        if givingUp { stop(reason: .systemDisabled) }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(NotificationCenter, Notification.Name, StopReason)] = [
            (workspace, NSWorkspace.willSleepNotification, .sleep),
            (workspace, NSWorkspace.screensDidSleepNotification, .displaySleep),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (screenLockCenter, Self.screenIsLocked, .screenLocked),
        ]
        for (center, name, reason) in events {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop(reason: reason) }
            }))
        }
        let screens = NotificationCenter.default
        observers.append((screens, screens.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showOverlays() }
        }))
    }

    static let screenIsLocked = Notification.Name("com.apple.screenIsLocked")

    /// One overlay per display, rebuilt when displays come or go.
    private func showOverlays() {
        for panel in overlays { panel.close() }
        overlays = NSScreen.screens.map { KeyboardLockOverlayPanel(state: overlay, screen: $0) }
        guard !AppController.offscreen else { return }
        bringAppToFront()   // so the first click on Unlock is taken
        for panel in overlays { panel.orderFrontRegardless() }
        overlays.first?.makeKey()
    }

    var overlayCount: Int { overlays.count }

    // MARK: Messages

    func showGuide() {
        let guide = self.guide ?? KeyboardLockGuideController(lock: self)
        self.guide = guide
        guide.show()
    }

    func guideClosed() {
        guide = nil
        app.windowClosed()
    }

    private func showFailure(_ problem: String) {
        present(ConfirmationSpec(kind: .warning, title: "The keyboard wasn't locked",
                                 body: "\(problem). The keyboard works as usual. If you just turned on Accessibility "
                                    + "for Nookshaw, quit and reopen Nookshaw, then try again.",
                                 primary: "OK", secondary: nil, icon: .keyboard))
    }

    private func showStoppedNotice() {
        present(ConfirmationSpec(kind: .info, title: "Keyboard lock stopped",
                                 body: "macOS turned the keyboard block off, so Nookshaw unlocked the keyboard.",
                                 primary: "OK", secondary: nil, icon: .keyboard))
    }

    /// Later, not from inside the tap's callback or the menu's action. A lone OK, as the alerts had.
    private func present(_ notice: ConfirmationSpec) {
        guard !AppController.offscreen else { return }
        DispatchQueue.main.async { Confirm.run(notice) }   // `run` brings the app to the front
    }
}

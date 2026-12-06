import AppKit
import NookshawKit

/// Notices new copies. macOS has no "clipboard changed" notification, so this reads the pasteboard's change count
/// every 0.5 s (0.2 s tolerance, so macOS can group the wake-ups): one integer from the pasteboard server. Contents are
/// read only when it changed, and only after the type list passed `ClipPrivacy`, on a queue of their own (a huge text
/// or picture, or data the source app renders on demand, never holds up the main thread). The timer stops while
/// recording is off or paused and while the screen sleeps or the session is locked, so then nothing wakes at all.
final class ClipboardWatcher {
    struct Copy {
        let content: ClipContent
        let sourceBundleID: String?
        let sourceName: String?
    }

    static let interval: TimeInterval = 0.5
    static let tolerance: TimeInterval = 0.2

    let pasteboard: NSPasteboard
    var excluded: Set<String>
    /// Called on the main thread with each copy that may be recorded.
    var onCopy: (Copy) -> Void = { _ in }
    /// Debug runs only (`-debugClipboardSource`): the app the copies count as coming from.
    var sourceOverride: String?
    private var wanted = false
    private var pause = ClipWatchPause()
    nonisolated(unsafe) private var timer: Timer?   // main thread, and deinit
    private var lastChange: Int
    /// The change count Nookshaw itself last produced (Copy, Paste): never recorded as a new copy. Counts only grow, so
    /// one that was never seen (two writes in one tick) can't match a later copy.
    private var ownChange: Int?
    /// Reads and classifies a copy's contents, one at a time so copies keep their order.
    private let reader = DispatchQueue(label: "Nookshaw.clipboard.read", qos: .utility)
    nonisolated(unsafe) private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(pasteboard: NSPasteboard, excluded: Set<String>) {
        self.pasteboard = pasteboard
        self.excluded = excluded
        lastChange = pasteboard.changeCount
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let sleeps: [(NotificationCenter, Notification.Name, ClipWatchPause.Reason, Bool)] = [
            (workspace, NSWorkspace.screensDidSleepNotification, .displayAsleep, true),
            (workspace, NSWorkspace.screensDidWakeNotification, .displayAsleep, false),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .locked, true),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .locked, false),
        ]
        for (center, name, reason, on) in sleeps {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(reason, on) }
            }))
        }
    }

    deinit {
        timer?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    var isRunning: Bool { timer != nil }

    /// Recording on and not paused: check while the screen is awake.
    func setActive(_ on: Bool) {
        wanted = on
        ownChange = nil
        update()
    }

    /// Nookshaw just wrote this change itself.
    func ownWrite() {
        ownChange = pasteboard.changeCount
    }

    private func setPaused(_ reason: ClipWatchPause.Reason, _ on: Bool) {
        guard pause.set(reason, on) else { return }
        update()
    }

    private func update() {
        let run = wanted && !pause.isPaused
        guard run != isRunning else { return }
        if run {
            // What was copied while it wasn't looking (paused, asleep) is never picked up afterwards.
            lastChange = pasteboard.changeCount
            let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            timer.tolerance = Self.tolerance
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
        let why = pause.reasons.map(\.rawValue).sorted().joined(separator: ", ")
        log("clipboard: watching \(run ? "on" : "off")\(wanted && pause.isPaused ? " (\(why))" : "")")
    }

    private func check() {
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        if change == ownChange {
            ownChange = nil
            return
        }
        // The type list first: a concealed or transient copy's contents are never read.
        let types = pasteboard.types?.map(\.rawValue) ?? []
        let front = NSWorkspace.shared.frontmostApplication
        let source = sourceOverride ?? front?.bundleIdentifier
        guard ClipPrivacy.shouldRecord(types: types, sourceBundleID: source, excluded: excluded) else {
            let marked = !ClipPrivacy.excludedTypes.isDisjoint(with: types)
            log("clipboard: skipped (\(marked ? "concealed or transient" : "excluded app"))")
            return
        }
        let name = sourceOverride == nil ? front?.localizedName : sourceOverride
        nonisolated(unsafe) let pasteboard = pasteboard
        reader.async { [weak self] in
            let snapshot = ClipboardSnapshot(types: types, dataReader: { type in
                pasteboard.data(forType: NSPasteboard.PasteboardType(type))
            }, fileURLs: {
                (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
                    ?? []
            })
            // Copied over while it was read: the contents may mix both copies, and the next tick records the new one.
            guard let content = ClipClassifier.classify(snapshot), pasteboard.changeCount == change else { return }
            DispatchQueue.main.async {
                self?.onCopy(Copy(content: content, sourceBundleID: source, sourceName: name))
            }
        }
    }
}

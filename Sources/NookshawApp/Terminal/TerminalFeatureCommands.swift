import AppKit
import ApplicationServices
import NookshawKit
import Observation

/// The feature commands (`lock`, `next`, `meetings`, `join`, `shelf`, `dupes`, `ask`): each calls its feature's own
/// action, the one its menu or window calls, so the terminal gets the same rules (permissions, power, disclosure) and
/// can do nothing the app's own controls can't. Arguments are the ones `FeatureCommands` builds in the CLI.
extension TerminalController {
    func registerFeatures() {
        registerLock()
        registerMeetings()
        registerShelf()
        registerDuplicates()
        registerAsk()
    }

    // MARK: Keyboard lock

    static let lockPermission = "Nookshaw needs Accessibility permission to lock the keyboard. Turn Nookshaw on in System "
        + "Settings → Privacy & Security → Accessibility, then quit and reopen Nookshaw."

    private func registerLock() {
        registry.register("lock", availability: { [weak self] in
            // A debug run's simulated block needs no permission (and never makes the real tap).
            guard let lock = self?.app.keyboardLock, lock.debugBlocker == nil, !AXIsProcessTrusted() else { return .available }
            return .disabled(Self.lockPermission)
        }) { [weak self] _, _ in
            guard let lock = self?.app.keyboardLock else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            let timeout = Int(KeyboardLockSettings.load().timeout)
            let how = "Press Esc 5 times within 3 seconds to unlock; it unlocks by itself after "
                + (timeout % 60 == 0 ? "\(timeout / 60) min." : "\(timeout) s.")
            if lock.isLocked {
                return .object(["locked": .bool(true), "timeout": .integer(Int64(timeout)),
                                "message": .string("The keyboard is already locked. " + how)])
            }
            lock.startLock()
            guard lock.isLocked else {
                throw ControlFailure(.failed, "The keyboard wasn't locked: Nookshaw says why in its window.")
            }
            return .object(["locked": .bool(true), "timeout": .integer(Int64(timeout)),
                            "message": .string("Keyboard locked for cleaning. " + how)])
        }
    }

    // MARK: Meetings

    private func registerMeetings() {
        let availability: () -> ControlAvailability = { [weak self] in
            guard let meetings = self?.app.meetings else { return .available }
            guard meetings.enabled else { return .disabled("Meetings is off. Turn it on in Nookshaw's Settings → Meetings.") }
            switch meetings.source.access {
            case .granted, nil: return .available
            case .notDetermined:
                return .disabled("Nookshaw hasn't asked to read your calendars yet. Click Allow in Nookshaw's Settings → Meetings.")
            default:
                return .disabled("Nookshaw can't read your calendars. Allow it in System Settings → Privacy & Security → "
                                 + "Calendars.")
            }
        }
        registry.register("next", availability: availability) { [weak self] _, _ in
            guard let self, let event = nextMeeting() else { throw ControlFailure(.empty, "No more meetings today or tomorrow.") }
            return .object(["meeting": meetingValue(event, number: today().timed.firstIndex(of: event).map { $0 + 1 })])
        }
        registry.register("meetings", availability: availability) { [weak self] _, _ in
            guard let self else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            let day = today()
            guard !day.timed.isEmpty || !day.allDay.isEmpty else { throw ControlFailure(.empty, "No more meetings today.") }
            return .object(["meetings": .array(day.timed.enumerated().map { meetingValue($1, number: $0 + 1) }),
                            "all_day": .array(day.allDay.map { meetingValue($0, number: nil) })])
        }
        // The n-th of `nook meetings`, else the next one; opened by the menu's own Join.
        registry.register("join", availability: availability) { [weak self] request, _ in
            guard let self else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            let timed = today().timed
            let event: CalendarEvent
            if let n = request.integer("n") {
                guard timed.indices.contains(n - 1) else {
                    throw timed.isEmpty ? ControlFailure(.empty, "No more meetings today.")
                        : ControlFailure(.usage, "There's no meeting \(n) today: `nook meetings` numbers them 1 to \(timed.count).")
                }
                event = timed[n - 1]
            } else {
                guard let next = nextMeeting() else { throw ControlFailure(.empty, "No more meetings today or tomorrow.") }
                event = next
            }
            guard let link = event.meetingLink else {
                throw ControlFailure(.failed, "“\(MeetingLabels.short(event.title))” has no meeting link.")
            }
            app.meetings.join(event)
            let how = switch link.provider {
            case .meet: "on Google Meet"
            case .zoom: "on Zoom"
            case .teams: "on Teams"
            case .webex: "on Webex"
            case .other: "in the browser"
            }
            return .object(["meeting": meetingValue(event, number: timed.firstIndex(of: event).map { $0 + 1 }),
                            "message": .string("Joining “\(MeetingLabels.short(event.title))” \(how).")])
        }
    }

    /// What the menu's "Next up" leads with: the meeting on now, else the next one today, else tomorrow's first.
    private func nextMeeting() -> CalendarEvent? {
        app.meetings.nextUp(now: MeetingsClock.now()).first
    }

    /// The rest of today, as the Meetings view shows it.
    private func today() -> (allDay: [CalendarEvent], timed: [CalendarEvent]) {
        let day = app.meetings.days(now: MeetingsClock.now()).first
        return (day?.allDay ?? [], day?.timed ?? [])
    }

    private func meetingValue(_ event: CalendarEvent, number: Int?) -> ControlValue {
        let format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("jmm")
        format.timeZone = MeetingsClock.calendar.timeZone
        let iso = ISO8601DateFormatter()
        iso.timeZone = MeetingsClock.calendar.timeZone
        let link = event.meetingLink
        var fields: [String: ControlValue] = [
            "title": .string(event.title), "start": .string(iso.string(from: event.start)),
            "end": .string(iso.string(from: event.end)), "all_day": .bool(event.isAllDay),
            "time": .string("\(format.string(from: event.start))–\(format.string(from: event.end))"),
            "soon": .string(MeetingLabels.soon(start: event.start, now: MeetingsClock.now())),
            "calendar": .string(app.meetings.calendar(event.calendarID)?.title ?? event.calendarID),
            "link": link.map { .string($0.webURL.absoluteString) } ?? .null,
            "provider": link.map { .string($0.provider.rawValue) } ?? .null,
        ]
        if let number { fields["number"] = .integer(Int64(number)) }
        return .object(fields)
    }

    // MARK: Drop shelf

    private func registerShelf() {
        registry.register("shelf") { [weak self] request, _ in
            guard let shelf = self?.app.shelf else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            switch request.text("action") ?? "show" {
            case "show":
                shelf.show()
                return .object(["shown": .bool(true), "message": .string("The shelf is showing.")])
            case "list":
                await withCheckedContinuation { done in shelf.refresh { done.resume() } }
                guard !shelf.entries.isEmpty else { throw ControlFailure(.empty, "The shelf is empty.") }
                return .object(["items": .array(shelf.entries.map(Self.shelfValue))])
            case "clear":
                await withCheckedContinuation { done in shelf.clear { done.resume() } }
                return .object(["cleared": .bool(true),
                                "message": .string("Cleared the shelf. Your files weren't touched.")])
            case "add":
                // Files are only referenced, as a drop would: never opened or run. The CLI sent absolute paths
                // that existed; they're checked again here, as the app is what acts on them.
                guard case .array(let values) = request.args["paths"], !values.isEmpty else {
                    throw ControlFailure(.usage, "Add which files? nook shelf add <paths>...")
                }
                let paths = try values.map { value -> String in
                    guard case .string(let path) = value else { throw ControlFailure(.usage, "Paths must be text.") }
                    guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else {
                        throw ControlFailure(.failed, "No such file or folder: \(path)")
                    }
                    return path
                }
                // The count comes from the add itself, so a drop or removal in the window meanwhile can't skew it.
                let added = await withCheckedContinuation { done in
                    shelf.add(paths.map { .file(URL(fileURLWithPath: $0)) }, from: "terminal") { done.resume(returning: $0) }
                }
                if added == 0, let problem = shelf.message { throw ControlFailure(.failed, problem) }
                let note = shelf.message.map { " (\($0))" } ?? ""
                return .object(["added": .integer(Int64(added)), "count": .integer(Int64(shelf.entries.count)),
                                "message": .string(added == paths.count
                                    ? "Added \(added) \(added == 1 ? "item" : "items") to the shelf."
                                    : "Added \(added) of \(paths.count) to the shelf; the rest were on it already\(note).")])
            default:
                throw ControlFailure(.usage, "nook shelf [add <paths>...|list|clear]")
            }
        }
    }

    private static func shelfValue(_ entry: ShelfEntry) -> ControlValue {
        .object(["kind": .string(entry.item.kind.rawValue), "title": .string(entry.title),
                 "path": entry.item.kind == .file ? entry.item.path.map(ControlValue.string) ?? .null : .null,
                 "link": entry.link.map { .string($0.absoluteString) } ?? .null,
                 "missing": .bool(entry.isMissing)])
    }

    // MARK: Duplicates

    /// Runs the Duplicates window's own scan (its power rules: it waits on battery or when warm, and says so), streams
    /// its progress, and prints the groups. Deleting stays in the window, behind its confirmation.
    private func registerDuplicates() {
        registry.register("dupes") { [weak self] request, emit in
            guard let app = self?.app, let dupes = app.duplicates else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            var startedHere = false
            if dupes.isScanning {
                try emit("progress", ["message": .string("A scan is already running in Nookshaw; following it.")])
            } else {
                // A new scan would clear the report a Move to Trash is working from, and lose its outcome.
                guard !dupes.moving else {
                    throw ControlFailure(.failed, "The Duplicates window is busy moving files to the Trash. Try again "
                                         + "when it's done.")
                }
                if let folder = request.text("folder") {
                    guard dupes.debugIndex != nil
                            || app.model.settings.roots.contains(where: { FolderSelection.isInside(folder, $0.path) }) else {
                        throw ControlFailure(.usage, "\(tildePath(folder)) isn't in Nookshaw's folders. Add it in Settings → "
                                             + "Folders first.")
                    }
                    dupes.folder = folder
                } else if dupes.debugIndex == nil {
                    dupes.folder = nil
                }
                dupes.scan()
                startedHere = true
            }
            var sent: (phase: DuplicateProgress.Phase, at: Date)?
            while dupes.isScanning {
                if let progress = dupes.progress,
                   sent?.phase != progress.phase || Date().timeIntervalSince(sent?.at ?? .distantPast) >= 1 {
                    do { try emit("progress", Self.progressFields(progress)) } catch {
                        // The terminal went away (^C): a scan it started stops too.
                        if startedHere { dupes.cancel() }
                        throw error
                    }
                    sent = (progress.phase, Date())
                }
                // Woken by the scan's next change, or after a minute so a long wait still says it's waiting.
                await TerminalWait.change(timeout: 60) { _ = dupes.phase; _ = dupes.progress }
            }
            switch dupes.phase {
            case .failed(let why): throw ControlFailure(.failed, why)
            case .cancelled: throw ControlFailure(.failed, "The scan was cancelled.")
            default: break
            }
            guard let report = dupes.report else { throw ControlFailure(.failed, "The scan gave no results.") }
            guard !report.groups.isEmpty else {
                throw ControlFailure(.empty, "No duplicates among \(report.candidateCount) files.")
            }
            return Self.reportValue(report)
        }
    }

    private static func progressFields(_ progress: DuplicateProgress) -> [String: ControlValue] {
        let counted = progress.total > 0 ? " \(progress.completed) of \(progress.total)" : ""
        let message = switch progress.phase {
        case .scope: "Looking at the index…"
        case .quickHash: "Checking file starts\(counted)…"
        case .fullHash: "Reading whole files\(counted)…"
        case .lookAlikes: "Comparing pictures\(counted)…"
        case .waiting: "waiting: \(progress.waitingReason ?? "the power rules say wait")"
        case .finished: "Done."
        }
        var fields: [String: ControlValue] = ["phase": .string(progress.phase.rawValue),
                                              "completed": .integer(Int64(progress.completed)),
                                              "total": .integer(Int64(progress.total)), "message": .string(message)]
        if let reason = progress.waitingReason { fields["waiting"] = .string(reason) }
        return fields
    }

    private static func reportValue(_ report: DuplicateReport) -> ControlValue {
        let skipped = report.skipped
        return .object([
            "groups": .array(report.groups.map { group in
                .object(["kind": .string(group.kind.rawValue), "members": .array(group.members.map { member in
                    .object(["path": .string(member.path), "kind": .string(member.kind.rawValue),
                             "size": .integer(member.size), "modified": .number(member.mtime),
                             "keep": .bool(member.id == group.keepID)])
                })])
            }),
            "files": .integer(Int64(report.candidateCount)),
            "suggested_bytes": .integer(report.suggestedBytesToFree),
            "comparisons_capped": .bool(report.comparisonsTruncated),
            "skipped": .object(["changed": .integer(Int64(skipped.stale)), "cloud_only": .integer(Int64(skipped.cloudOnly)),
                                "hard_links": .integer(Int64(skipped.hardLinks)),
                                "unreadable": .integer(Int64(skipped.unreadable))]),
        ])
    }

    // MARK: Ask

    static let askCloud = "Your AI provider is a cloud service, and Nookshaw asks before sending your files to one. Ask "
        + "in Nookshaw's Ask window (it shows what would be sent), or choose the local model in Settings → AI."

    /// One question through `AIActions.ask`, the Ask window's own: AI must be on and the local model follows the power
    /// rules. A warning that needs an answer refuses here, with its reason, rather than putting an alert up in the app
    /// (behind the terminal, maybe) while the command hangs. A cloud provider is refused before anything is read, since
    /// its disclosure must be confirmed in the app. The answer streams as `text` events; the local model goes when idle,
    /// as after any request.
    private func registerAsk() {
        registry.register("ask", availability: { [weak self] in
            guard let ai = self?.app.ai else { return .available }
            guard ai.isOn else { return .disabled("AI is off. Turn it on in Nookshaw's Settings → AI.") }
            return ai.config.provider.isCloud && ai.debugProvider == nil ? .disabled(Self.askCloud) : .available
        }) { [weak self] request, emit in
            guard let ai = self?.app.ai else { throw ControlFailure(.failed, "Nookshaw is quitting.") }
            guard let question = request.text("q") else { throw ControlFailure(.usage, "Ask what? nook ask \"<question>\"") }
            let asking = TerminalAsk()
            asking.task = Task {
                await ai.actions.ask(question, canPrompt: false) { soFar in
                    // Held back while it may still be NOT_FOUND, as the Ask window does; then only what's new.
                    guard !Ask.mayBeNotFound(soFar), soFar.hasPrefix(asking.sent), soFar.count > asking.sent.count else { return }
                    do { try emit("text", ["text": .string(String(soFar.dropFirst(asking.sent.count)))]) } catch {
                        asking.task?.cancel()   // the terminal went away: stop the model
                    }
                    asking.sent = soFar
                }
            }
            switch await asking.task!.value {
            case .failure(.noModel(let why)): throw ControlFailure(.disabled, why)
            case .failure(.failed(let why)): throw ControlFailure(.failed, why)
            case .success(let answer) where answer.stopped: throw ControlFailure(.failed, "Stopped.")
            case .success(let answer) where answer.notFound:
                throw ControlFailure(.empty, "Not found in your files"
                                     + (answer.lookedAt.isEmpty ? "." : " (looked at \(answer.lookedAt.count) files)."))
            case .success(let answer):
                return .object([
                    "answer": .string(answer.text),
                    "citations": .array(answer.citations.map {
                        .object(["number": .integer(Int64($0.number)), "path": .string($0.path),
                                 "place": .string($0.place)])
                    }),
                    "provider": answer.provider.map(ControlValue.string) ?? .null,
                ])
            }
        }
    }
}

/// One `nook ask`: what has been sent so far, and the request to stop if the terminal goes.
private final class TerminalAsk {
    var sent = ""
    var task: Task<Result<AskAnswer, AIActions.Failure>, Never>?
}

enum TerminalWait {
    /// Returns once anything `read` reads changes, or after `timeout` seconds, whichever is first.
    static func change(timeout: TimeInterval, _ read: @escaping () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once { continuation.resume() }
            withObservationTracking(read) { DispatchQueue.main.async { once.run() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.run() }
        }
    }

    private final class Once: @unchecked Sendable {
        private var body: (() -> Void)?
        init(_ body: @escaping () -> Void) { self.body = body }
        /// On the main queue only.
        func run() {
            let body = self.body
            self.body = nil
            body?()
        }
    }
}

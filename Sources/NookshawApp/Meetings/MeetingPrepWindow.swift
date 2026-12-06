import AppKit
import NookshawKit
import Quartz
import SwiftUI

/// One meeting's prep: its search text (editable; the calendar event never changes), what was found and how it went.
/// Lives as long as the details window shows this meeting, and so does its cache of outcomes by search text.
@Observable
final class MeetingPrep {
    enum Phase: Equatable {
        case searching
        /// Only generic words or invite boilerplate in the title and notes.
        case nothingToSearch
        case notReady(noFolders: Bool)
        case found(meaning: Bool, stillIndexing: Bool)
    }

    let event: CalendarEvent
    /// What's in the field.
    var text: String
    /// What the shown results were searched for.
    private(set) var searched = ""
    private(set) var phase = Phase.searching
    private(set) var rows: [ResultRow] = []
    var selection: String?
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private var cache: [String: PrepOutcome] = [:]
    @ObservationIgnored private var generation = 0
    /// Prep searches run, for debug runs to wait on.
    @ObservationIgnored private(set) var finished = 0

    init(event: CalendarEvent, includeAttendees: Bool, engine: Engine) {
        self.event = event
        self.engine = engine
        text = MeetingPrepQuery.build(title: event.title, notes: event.notes, attendees: event.attendeeNames,
                                      includeAttendees: includeAttendees, ownIdentities: [NSFullUserName()]) ?? ""
        if text.isEmpty {
            phase = .nothingToSearch
            log("prep: nothing to search for in this meeting")
        }
    }

    var selectedRow: ResultRow? { rows.first { $0.id == selection } }

    /// Searches for the field's text (the built text at first; again on Return).
    func run() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let current = generation
        searched = query
        guard !query.isEmpty else {
            rows = []
            phase = .nothingToSearch
            finished += 1
            return
        }
        if let cached = cache[query] {
            log("prep: cached results")
            return show(cached, for: query)
        }
        phase = .searching
        Task { [engine, weak self] in
            let outcome = await engine.prepSearch(query) { [weak self] hits in
                guard let self, current == generation else { return }
                rows = hits.map { ResultRow($0, terms: Searcher.terms(query)) }
            }
            guard let self, current == generation else { return }
            cache[query] = outcome
            show(outcome, for: query)
        }
    }

    private func show(_ outcome: PrepOutcome, for query: String) {
        switch outcome {
        case .notReady(let noFolders):
            rows = []
            phase = .notReady(noFolders: noFolders)
        case .found(let hits, let meaning, let stillIndexing):
            rows = hits.map { ResultRow($0, terms: Searcher.terms(query)) }
            phase = .found(meaning: meaning, stillIndexing: stillIndexing)
        }
        if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        finished += 1
    }
}

/// The meeting details window: when, where, Join, and the meeting's related files. Built when first shown and freed
/// when closed. A `QuickLookWindow`, so Quick Look shows the selected result while it's in front.
final class MeetingPrepWindowController: NSObject, NSWindowDelegate {
    unowned let prep: MeetingPrepController
    private var window: QuickLookWindow?
    private(set) var current: MeetingPrep?

    init(prep: MeetingPrepController) {
        self.prep = prep
    }

    var isOpen: Bool { window != nil }
    var isVisible: Bool { window?.isVisible == true }

    /// Shows `event` and runs its prep (from the cache when it's the same meeting and text again).
    func show(_ event: CalendarEvent) {
        if current?.event.occurrenceID != event.occurrenceID {
            current = MeetingPrep(event: event, includeAttendees: prep.settings.prepAttendees, engine: prep.app.engine)
        }
        let window = self.window ?? makeWindow()
        window.contentView = NSHostingView(rootView: MeetingDetailsView(prep: current!, controller: self).nookWindow())
        window.title = event.title.isEmpty ? "Meeting" : event.title
        prep.app.present(window)
        current!.run()
    }

    func close() {
        window?.close()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    func open(_ row: ResultRow) {
        prep.app.engine.open(row)
    }

    func quickLook(_ row: ResultRow) {
        current?.selection = row.id
        window?.previewURL = row.url
        guard !AppController.offscreen else { return log("prep: quick look \(row.name) (offscreen: not shown)") }
        let panel = QLPreviewPanel.shared()!
        panel.reloadData()
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
        QuickLookMoment.show(row, in: panel)
    }

    private func makeWindow() -> QuickLookWindow {
        let window = QuickLookWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
        window.applyNookTitledChrome()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 420, height: 360)
        window.center()
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        window?.contentView = nil
        window = nil
        current = nil   // and its cached results with it
        prep.app.windowClosed()
    }
}

/// The meeting under a display-font title: its date and time, its calendar, and the one filled Join; then its related
/// files.
struct MeetingDetailsView: View {
    let prep: MeetingPrep
    let controller: MeetingPrepWindowController

    var body: some View {
        let event = prep.event
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(event.title.isEmpty ? "Meeting" : event.title)
                        .font(.nookDisplay(32))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    // "20 Oct · 3:30 – 4:00 PM"
                    Text(event.start.formatted(Date.FormatStyle(timeZone: MeetingsClock.calendar.timeZone)
                        .day().month(.abbreviated))
                         + " · \(MeetingsView.time(event.start)) – \(MeetingsView.time(event.end))")
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                    if let calendar = controller.prep.meetings.calendar(event.calendarID) {
                        NookTag(calendar.title, style: .accent2, label: "Calendar: \(calendar.title)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if event.meetingLink != nil {
                    Button { controller.prep.meetings.join(event) } label: {
                        Label { Text("Join") } icon: { Image(nook: .video).nookIcon(size: 14) }
                    }
                    .buttonStyle(.nook(.primary))
                }
            }
            RelatedFiles(prep: prep, controller: controller)
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 24)
        .frame(minWidth: 420, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The meeting's own files that look related: the search text (edit it and press Return to search again), then the
/// results as search results (open, Show in Finder, Copy, Quick Look, drag out), or why there are none.
private struct RelatedFiles: View {
    @Bindable var prep: MeetingPrep
    let controller: MeetingPrepWindowController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Related files")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                if prep.phase == .searching { ProgressView().controlSize(.small).accessibilityLabel("Searching") }
                Spacer()
            }
            PillField("Words to search your files for", text: $prep.text, size: .medium, onSubmit: { prep.run() })
            Text("Found with Nookshaw's index on this Mac, from the meeting's title and notes. Editing this never "
                 + "changes the meeting.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            content
                .padding(.top, 12)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        switch prep.phase {
        case .nothingToSearch:
            NookEmptyState(icon: .fileSearch, title: "Nothing to search for",
                           message: "This meeting's title and notes have no words to look for. Type some above and "
                            + "press Return.")
        case .notReady(let noFolders):
            NookEmptyState(icon: noFolders ? .folder : .hardDrive, title: "The index isn't ready yet",
                           message: noFolders
                            ? "Choose folders to search in Settings first: related files come from Nookshaw's index."
                            : "Nookshaw is still reading your folders for the first time. Try again once it's done.")
        case .searching where prep.rows.isEmpty:
            Spacer(minLength: 0)
        case .found where prep.rows.isEmpty:
            NookEmptyState(icon: .fileSearch, title: "Nothing related yet",
                           message: "No files match “\(prep.searched)”. Try a project or person's name.", compact: true)
        default:
            VStack(alignment: .leading, spacing: 8) {
                if case .found(let meaning, let stillIndexing) = prep.phase {
                    if !meaning { note("Meaning search isn't available yet: these match your words only.") }
                    if stillIndexing { note("Still indexing: more related files may show up later.") }
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(prep.rows) { row in
                            ResultRowView(row: row, selected: prep.selection == row.id)
                                .background(FileDragArea(url: row.url, openTitle: openTitle(row),
                                                         onClick: { prep.selection = row.id },
                                                         onOpen: { controller.open(row) },
                                                         extraActions: { _ in [ActionMenuItem("Quick Look") {
                                                             controller.quickLook(row)
                                                         }] }))
                        }
                    }
                }
            }
        }
    }

    private func openTitle(_ row: ResultRow) -> String {
        row.place.map { "Open at \($0)" } ?? "Open"
    }

    private func note(_ text: String) -> some View {
        Label { Text(text) } icon: { Image(nook: .info).nookIcon(size: 11) }
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
    }
}

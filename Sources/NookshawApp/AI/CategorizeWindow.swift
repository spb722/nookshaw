import AppKit
import NookshawKit
import Observation
import SwiftUI

/// The categorize batch in the app: the scope the user picks (folders, kinds), its count and the provider, confirmed
/// before anything starts; then the progress, Pause/Resume and Cancel, here and in the menu. One batch at a time. A
/// batch cut off by a quit waits as "paused" until the user resumes it; nothing starts by itself.
@Observable
final class AICategorizer {
    var folders: [String: Bool] = [:]
    var kinds: Set<FileKind> = []
    private(set) var plan: AIActions.CategorizePlan?
    private(set) var counting = false
    private(set) var progress: CategorizeBatch.Progress?
    /// A paused batch (from this run or an earlier one) that Resume continues.
    private(set) var paused: BatchJob?
    /// When the batch shown (running, ended or paused) was started.
    private(set) var started: Date?
    private(set) var problem: String?
    @ObservationIgnored private var batch: CategorizeBatch?
    /// Between Start (or Resume) and the batch running: a second click does nothing.
    @ObservationIgnored private var starting = false
    @ObservationIgnored private unowned let app: AppController
    @ObservationIgnored private unowned let ai: AIController
    @ObservationIgnored private lazy var window = CategorizeWindowController(app: app, ai: ai, model: self)
    /// The batch's confirmation; offscreen debug runs answer it themselves.
    @ObservationIgnored var confirm: (Int, String) -> Bool = { AICategorizer.confirmAlert(count: $0, provider: $1) }

    static let kindChoices: [FileKind] = [.pdf, .doc, .screenshot, .image, .audio, .video]

    init(app: AppController, ai: AIController) {
        self.app = app
        self.ai = ai
    }

    var isVisible: Bool { window.isVisible }
    var isRunning: Bool { batch != nil }
    /// A paused batch's counts, for its Resume.
    var pausedCounts: BatchCounts? {
        paused.flatMap { try? ai.store.open()?.counts($0.id) }
    }

    private func isWaiting(_ status: CategorizeBatch.Status) -> Bool {
        if case .waiting = status { true } else { false }
    }

    func show() {
        if folders.isEmpty {
            for root in app.model.settings.roots { folders[root.path] = true }
        }
        if batch == nil {
            paused = ai.actions.pausedBatch()
            if let paused { started = paused.created }
        }
        window.showWindow()
        if plan == nil, batch == nil, paused == nil { recount() }
    }

    func close() { window.close() }

    func snapshot(to url: URL) throws { try window.snapshot(to: url) }

    var scope: BatchScope {
        BatchScope(folders: folders.filter(\.value).map(\.key).sorted(),
                   kinds: kinds.isEmpty ? nil : Self.kindChoices.filter(kinds.contains))
    }

    /// Counts what the scope covers (and what an earlier batch already did).
    func recount() {
        counting = true
        let scope = scope
        Task { [weak self] in
            guard let self else { return }
            let plan = await ai.actions.planCategorize(scope)
            guard plan.scope == self.scope else { return }
            self.plan = plan
            counting = false
        }
    }

    func start() {
        guard let plan, batch == nil, !starting else { return }
        (problem, starting) = (nil, true)
        Task { [weak self] in
            guard let self else { return }
            defer { starting = false }
            switch await ai.actions.startCategorize(plan, confirm: confirm) {
            case .success(let batch): run(batch)
            case .failure(let failure): problem = failure.description
            }
        }
    }

    func resume() {
        guard let paused, batch == nil, !starting else { return }
        (problem, starting) = (nil, true)
        Task { [weak self] in
            guard let self else { return }
            defer { starting = false }
            switch await ai.actions.resumeCategorize(paused) {
            case .success(let batch): run(batch)
            case .failure(let failure): problem = failure.description
            }
        }
    }

    private func run(_ batch: CategorizeBatch) {
        self.batch = batch
        paused = nil
        started = batch.job.created
        progress = CategorizeBatch.Progress(counts: (try? ai.store.open()?.counts(batch.job.id)) ?? BatchCounts(),
                                            current: nil, status: .running)
        let task = batch.start()
        Task { [weak self] in
            let status = await task.value
            guard let self else { return }
            log("ai: categorize batch \(batch.job.id) \(status.title.lowercased())")
            self.batch = nil
            // Paused, or stopped by model errors (saved as paused): Resume picks it up.
            if case .failed(let why) = status { problem = why }
            if !status.isEnd || status.isFailure {
                paused = ai.actions.pausedBatch()
                if let paused { started = paused.created }
            }
            plan = nil
            if status == .done || status == .cancelled { recount() }
        }
    }

    func pause() { batch?.pause() }

    /// After a batch ended: back to choosing a scope.
    func newBatch() {
        progress = nil
        recount()
    }

    func cancel() {
        if let batch {
            batch.cancel()
        } else if let paused {
            try? ai.store.open()?.setJobState(paused.id, .cancelled)
            self.paused = nil
            progress = nil
            recount()
        }
    }

    /// From the batch's task (`AIActions.batch`).
    func progressed(_ progress: CategorizeBatch.Progress) {
        self.progress = progress
        if let after = debugPauseAfter, progress.counts.finished >= after, isRunning {
            debugPauseAfter = nil
            pause()
            log("debug ai: batch paused at \(progress.counts.finished) of \(progress.counts.total)")
        }
    }

    /// `-debugAIBatchPauseAfter`: Pause as soon as this many are done, as the progress arrives.
    @ObservationIgnored var debugPauseAfter: Int?

    /// AI turned off or the app quitting: a running batch stops as paused, to resume later.
    func stop() { batch?.pause() }

    /// Asked before a batch starts; modal, since the batch waits on the answer. Start is the default, as it was.
    static func confirmAlert(count: Int, provider: String) -> Bool {
        guard !AppController.offscreen else { return false }
        var confirmed = false
        Confirm.ask(confirmation(count: count, provider: provider), in: nil) { confirmed = $0.confirmed }
        return confirmed
    }

    static func confirmation(count: Int, provider: String) -> ConfirmationSpec {
        let ran = WhereItRan(providerLabel: provider)
        let model = ran.model.flatMap { $0.isEmpty ? nil : $0 }
        // "Qwen3 4B on this Mac reads…", "Anthropic (claude-sonnet-5-5) reads…"
        let (cloud, reader) = switch ran.place {
        case .thisMac: (false, model.map { "\($0) on this Mac" } ?? "The model on this Mac")
        case .cloud(let name): (true, model.map { "\(name) (\($0))" } ?? name)
        }
        return ConfirmationSpec(kind: cloud ? .cloud : .info,
                                title: "Categorize \(count) \(count == 1 ? "file" : "files")?",
                                body: "\(reader) reads each file's name and the start of its text, one file at a "
                                    + "time. You can pause or cancel at any time; tags already given stay.",
                                primary: "Start", icon: cloud ? nil : .sparkles)
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        if let progress, batch != nil {
            let line = NSMenuItem(title: "Categorizing: \(progress.counts.finished) of \(progress.counts.total)"
                                  + (isWaiting(progress.status) ? " – \(progress.status.title)" : ""),
                                  action: nil, keyEquivalent: "")
            line.isEnabled = false
            return [line,
                    ActionMenuItem("Pause Categorizing") { [weak self] in self?.pause() },
                    ActionMenuItem("Cancel Categorizing") { [weak self] in self?.cancel() },
                    ActionMenuItem("Show Categorizing…") { [weak self] in self?.show() }]
        }
        if let paused = paused ?? ai.actions.pausedBatch() {
            let counts = (try? ai.store.open()?.counts(paused.id)) ?? BatchCounts()
            return [ActionMenuItem("Resume Categorizing (\(counts.finished) of \(counts.total))") { [weak self] in
                        self?.show()
                        self?.resume()
                    },
                    ActionMenuItem("Cancel Categorizing") { [weak self] in
                        self?.paused = paused
                        self?.cancel()
                    }]
        }
        return [ActionMenuItem("Categorize Files…") { [weak self] in self?.show() }]
    }
}

final class CategorizeWindowController: AIWindowController {
    private let model: AICategorizer

    init(app: AppController, ai: AIController, model: AICategorizer) {
        self.model = model
        super.init(app: app, ai: ai, title: "Categorize Files", size: NSSize(width: 520, height: 300))
    }

    override func makeContent() -> AnyView {
        AnyView(CategorizeView(model: model, provider: ai.providerLabel, roots: app.model.settings.roots.map(\.path)))
    }
}

/// Screen 38. Setup: the folders and kinds to sort, the count, and Start. A batch: its state as a tag, "n of m files
/// sorted" set large over a bar, when it started, and its actions in the footer (Pause and Cancel while it runs, Cancel
/// Batch and Resume once paused, New Batch once it ended).
struct CategorizeView: View {
    @Bindable var model: AICategorizer
    let provider: String
    let roots: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIContentScroll {
                VStack(alignment: .leading, spacing: 16) {
                    if let progress = model.progress, showsProgress(progress) {
                        batch(progress.counts, status: progress.status, current: progress.current)
                    } else if model.paused != nil {
                        batch(model.pausedCounts, status: .paused, current: nil)
                    } else {
                        setup
                    }
                    if let problem = model.problem {
                        AIProblem(text: problem)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
            }
            footer
        }
        .frame(minWidth: 440, minHeight: 240)
    }

    private func showsProgress(_ progress: CategorizeBatch.Progress) -> Bool {
        model.isRunning || (model.paused == nil && progress.status.isEnd)
    }

    @ViewBuilder private var footer: some View {
        if let progress = model.progress, showsProgress(progress) {
            AIFooter(provider: provider) {
                if model.isRunning {
                    Button("Cancel", role: .destructive) { model.cancel() }.buttonStyle(.nook(.ghost))
                    Button { model.pause() } label: {
                        Label { Text("Pause") } icon: { Image(nook: .pause).nookIcon(size: 13) }
                    }
                    .buttonStyle(.nook(.secondary))
                } else {
                    Button("New Batch…") { model.newBatch() }
                        .buttonStyle(.nook(.primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
        } else if model.paused != nil {
            AIFooter(provider: provider) {
                Button("Cancel Batch", role: .destructive) { model.cancel() }.buttonStyle(.nook(.ghost))
                Button { model.resume() } label: {
                    Label { Text("Resume") } icon: { Image(nook: .play).nookIcon(size: 13) }
                }
                .buttonStyle(.nook(.primary))
                .keyboardShortcut(.defaultAction)
            }
        } else {
            AIFooter(provider: provider, note: "Runs only when you start it; new files wait for the next batch.") {
                Button("Start…") { model.start() }
                    .buttonStyle(.nook(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.counting || (model.plan?.items.isEmpty ?? true))
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            NookPanelHeader("Tag files with categories, once",
                            subtitle: "Each file gets one or more of your categories (Settings → AI). Tags then work "
                                + "as search filters: type tag:invoice in the search.")
            GroupCard("Folders") {
                if roots.isEmpty {
                    SettingRow("No folders are searched yet.")
                }
                ForEach(roots, id: \.self) { root in
                    CardRow(verticalPadding: 9) {
                        Toggle(isOn: Binding(get: { model.folders[root] ?? false },
                                             set: { model.folders[root] = $0; model.recount() })) {
                            LocationLabel(path: root).foregroundStyle(Theme.text)
                        }
                        .toggleStyle(.nookCheckbox)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Kinds").font(.system(size: 14, weight: .bold)).accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    ForEach(AICategorizer.kindChoices, id: \.self) { kind in
                        PillToggleChip(kind.title, icon: AIFileTile.icon(for: kind),
                                       isOn: Binding(get: { model.kinds.contains(kind) }, set: { on in
                            if on { model.kinds.insert(kind) } else { model.kinds.remove(kind) }
                            model.recount()
                        }))
                    }
                }
                Text("None picked: every kind.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            if model.counting {
                AIStatus(text: "Counting…", icon: .search)
            } else if let plan = model.plan {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(plan.items.count) \(plan.items.count == 1 ? "file" : "files") with "
                         + WhereItRan(providerLabel: provider).text)
                        .font(.system(size: 14, weight: .semibold))
                    if plan.alreadyDone > 0 {
                        Text("\(plan.alreadyDone) done by an earlier batch and unchanged are left out")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
    }

    /// A batch, running, ended or paused (`counts` nil when a paused batch's can't be read).
    private func batch(_ counts: BatchCounts?, status: CategorizeBatch.Status, current: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            StateTag(status: status)
            if let counts {
                Text("\(counts.finished) of \(counts.total) files sorted")
                    .font(.nookDisplay(30))
                    .monospacedDigit()
                    .accessibilityAddTraits(.isHeader)
                BatchBar(fraction: Double(counts.finished) / Double(max(1, counts.total)))
                if counts.failed > 0 {
                    Text("\(counts.failed) without a category").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                }
            }
            if let current, model.isRunning {
                Label { Text((current as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle) } icon: {
                    Image(nook: .fileText).nookIcon(size: 12)
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            }
            Text(caption(status))
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func caption(_ status: CategorizeBatch.Status) -> String {
        let started = model.started.map { "Started \(Self.started($0))." } ?? ""
        switch status {
        case .paused, .waiting, .failed:
            return [started, "Resume continues with the rest and redoes files changed since."]
                .filter { !$0.isEmpty }.joined(separator: " ")
        default:
            return started
        }
    }

    /// "20 Oct at 9:52 PM", with the year only when it isn't this one.
    static func started(_ date: Date) -> String {
        let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let day = thisYear ? date.formatted(.dateTime.day().month(.abbreviated))
                           : date.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(day) at \(date.formatted(date: .omitted, time: .shortened))"
    }
}

/// The batch's state as a tag: sage while it runs, terracotta when paused or stopped, plain once it ended.
private struct StateTag: View {
    let status: CategorizeBatch.Status

    var body: some View {
        switch status {
        case .running: NookTag("Running", style: .accent2, icon: .play)
        case .waiting, .paused: NookTag(status.title, style: .accent, icon: .pause)
        case .failed: NookTag(status.title, style: .accent, icon: .info)
        case .done: NookTag("Done", style: .neutral, icon: .check)
        case .cancelled: NookTag("Cancelled", style: .neutral, icon: .circleX)
        }
    }
}

/// The batch's progress: a 12-point pill track with the terracotta share sorted.
private struct BatchBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(Theme.accent)
                .frame(width: max(fraction > 0 ? 12 : 0, geometry.size.width * min(1, max(0, fraction))))
        }
        .frame(height: 12)
        .background(Capsule().fill(Theme.text.opacity(0.12)))
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

extension CategorizeBatch.Status {
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }

    /// The batch ended (not paused).
    var isEnd: Bool {
        switch self {
        case .done, .cancelled, .failed: true
        default: false
        }
    }
}

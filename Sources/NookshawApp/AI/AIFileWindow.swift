import AppKit
import NookshawKit
import Observation
import SwiftUI

/// Summarize or Check one file (a search result): the summary as it streams, or a question's verdict with the quote
/// from the file that shows it and where it is. A quote that isn't in the file is never shown as evidence; the answer
/// is marked unverified instead.
@Observable
final class AIFileModel {
    enum Mode: Equatable {
        case summarize, check
    }

    enum Phase: Equatable {
        case idle, running, done
        case failed(String)
    }

    private(set) var mode = Mode.summarize
    private(set) var url = URL(fileURLWithPath: "/")
    private(set) var kind = FileKind.doc
    var question = ""
    private(set) var phase = Phase.idle
    private(set) var streamed = ""
    private(set) var progress: String?
    private(set) var summary: SummaryResult?
    private(set) var check: CheckResult?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let actions: AIActions

    init(actions: AIActions) {
        self.actions = actions
    }

    var isRunning: Bool { phase == .running }
    var name: String { url.lastPathComponent }

    func load(_ mode: Mode, url: URL, kind: FileKind) {
        stop()
        (self.mode, self.url, self.kind) = (mode, url, kind)
        (streamed, progress, summary, check, phase) = ("", nil, nil, nil, .idle)
    }

    func summarize() {
        guard !isRunning else { return }
        (streamed, progress, summary, phase) = ("", nil, nil, .running)
        let (path, kind) = (url.path, kind)
        task = Task { [weak self, actions] in
            let result = await actions.summarize(file: path, kind: kind, onProgress: { [weak self] step in
                switch step {
                case .reading(let part, let of): self?.progress = "Reading part \(part) of \(of)…"
                case .writing: self?.progress = nil
                }
            }, onText: { [weak self] text in
                guard self?.phase == .running else { return }
                self?.streamed = text
            })
            guard let self else { return }
            progress = nil
            switch result {
            case .success(let summary):
                self.summary = summary
                phase = .done
            case .failure(let failure):
                phase = .failed(failure.description)
            }
        }
    }

    func runCheck() {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning else { return }
        (progress, check, phase) = (nil, nil, .running)
        let (path, kind) = (url.path, kind)
        task = Task { [weak self, actions] in
            let result = await actions.check(file: path, kind: kind, question: question) { [weak self] part, of in
                self?.progress = of > 1 ? "Checking part \(part) of \(of)…" : "Checking…"
            }
            guard let self else { return }
            progress = nil
            switch result {
            case .success(let check):
                self.check = check
                phase = .done
            case .failure(let failure):
                phase = .failed(failure.description)
            }
        }
    }

    func stop() {
        task?.cancel()
    }
}

final class AIFileWindowController: AIWindowController {
    private(set) lazy var model = AIFileModel(actions: ai.actions)

    init(app: AppController, ai: AIController) {
        super.init(app: app, ai: ai, title: "Summary", size: NSSize(width: 580, height: 340))
    }

    override func makeContent() -> AnyView {
        AnyView(AIFileView(model: model, provider: { [weak ai] in ai?.providerLabel ?? "" },
                           openQuote: { [weak self] in self?.openQuote() },
                           openFile: { [weak self] in self?.openFile() },
                           copySummary: { [weak self] in self?.copySummary() }))
    }

    /// Summarize `url` now.
    func summarize(_ url: URL, kind: FileKind) {
        model.load(.summarize, url: url, kind: kind)
        showWindow()
        setTitle("Summary of \(url.lastPathComponent)")
        model.summarize()
    }

    /// Check `url`: the window, waiting for the question (asked at once when given).
    func check(_ url: URL, kind: FileKind, question: String? = nil) {
        model.load(.check, url: url, kind: kind)
        if let question { model.question = question }
        showWindow()
        setTitle("Check \(url.lastPathComponent)")
        if question != nil { model.runCheck() }
    }

    /// Opens the file at the quote's page, moment or line ("Open at page 4 →").
    func openQuote() {
        guard let check = model.check, let quote = check.quote else { return }
        let segment: SegmentKind = switch model.kind {
        case .pdf: .page
        case .audio, .video: .audio
        case .code: .lines
        default: .chunk
        }
        open(.place(path: model.url.path, kind: model.kind, segment: segment, loc: check.loc), words: quote)
    }

    /// The summarized file, in its app.
    func openFile() {
        NSWorkspace.shared.open(model.url)
    }

    func copySummary() {
        guard let summary = model.summary, !summary.noText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary.text, forType: .string)
    }

    override func closing() {
        model.stop()
    }
}

/// Screens 36 and 37. Summarize: "Summary of" the file, the summary set large, Copy and Open. Check: the file, the
/// question in a pill with Check, then the verdict on a tinted card with its quote and "Open at page n →".
struct AIFileView: View {
    @Bindable var model: AIFileModel
    /// The chosen provider's label, shown while it runs or after it failed (a finished result has its own).
    let provider: () -> String
    let openQuote: () -> Void
    let openFile: () -> Void
    let copySummary: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIContentScroll {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if model.mode == .check {
                        PillField("A yes/no question, or what to find (\"the signature date\")", text: $model.question,
                                  icon: .textSearch, size: .medium, onSubmit: { model.runCheck() }) {
                            Button("Check") { model.runCheck() }
                                .buttonStyle(.nook(.primary))
                                .keyboardShortcut(.defaultAction)
                                .disabled(model.isRunning || model.question.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    if let progress = model.progress {
                        AIStatus(text: progress)
                    }
                    if case .failed(let why) = model.phase {
                        AIProblem(text: why)
                    }
                    if model.mode == .summarize { summary } else { checkResult }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
                .textSelection(.enabled)
            }
            AIFooter(provider: (model.mode == .summarize ? model.summary?.provider : model.check?.provider)
                        ?? (model.phase == .idle ? nil : provider()),
                     stopped: model.summary?.stopped == true || model.check?.stopped == true,
                     note: model.summary.map { $0.parts > 1 ? "Read in \($0.parts) parts" : nil } ?? nil) {
                if model.isRunning {
                    Button("Stop") { model.stop() }
                        .buttonStyle(.nook(.secondary))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 240)
    }

    private var header: some View {
        HStack(spacing: 12) {
            AIFileTile(kind: model.kind)
            VStack(alignment: .leading, spacing: 1) {
                if model.mode == .summarize {
                    Text("Summary of").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                Text(model.name)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var summary: some View {
        if let summary = model.summary, summary.noText {
            AIStatus(text: summary.text, icon: .fileX)
        } else if let summary = model.summary {
            summaryText(summary.text)
            HStack(spacing: 8) {
                Button(action: copySummary) {
                    Label { Text("Copy") } icon: { Image(nook: .copy).nookIcon(size: 13) }
                }
                .buttonStyle(.nook(.secondary))
                Button(model.kind == .pdf ? "Open PDF" : "Open", action: openFile)
                    .buttonStyle(.nook(.ghost))
            }
        } else if !model.streamed.isEmpty {
            summaryText(model.streamed)
        }
    }

    /// A summary of a sentence or two is set in the display face, as the mock's; a longer one in large body text, which
    /// stays readable over several paragraphs.
    private func summaryText(_ text: String) -> some View {
        Text(text)
            .font(text.count <= 280 ? .nookDisplay(26) : .system(size: 17))
            .lineSpacing(text.count <= 280 ? 4 : 5)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var checkResult: some View {
        if let check = model.check {
            let look = VerdictLook(check.verdict)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(nook: look.icon).nookIcon(size: check.verdict == .notFound ? 20 : 26)
                        .accessibilityHidden(true)
                    Text(check.verdict.title)
                        .font(.nookDisplay(check.verdict == .notFound ? 22 : 28))
                        .fixedSize(horizontal: false, vertical: true)
                    if check.verdict != .notFound, !check.verified {
                        NookTag("Unverified", style: .accent)
                            .help("The model's evidence isn't in the file's text, so it isn't shown.")
                    }
                }
                .foregroundStyle(look.tint)
                .accessibilityElement(children: .combine)
                if let quote = check.quote {
                    Text("“\(quote)”")
                        .font(.system(size: 15)).italic()
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: openQuote) {
                        Text(check.place.isEmpty ? "Open the file →" : "Open at \(Self.spoken(check.place)) →")
                            .underline()
                    }
                        .buttonStyle(.plain)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(look.tint)
                } else if check.verdict != .notFound {
                    Text(check.rejectedQuote == nil
                         ? "No quote from the file supports this."
                         : "The quote the model gave isn't in the file, so it isn't shown as evidence.")
                        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(look.fill))
        } else if model.phase == .idle {
            Text("Nookshaw reads the file part by part and answers with the exact text that shows it.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "p. 4" as people say it after "Open at": "page 4"; "at 1:05" as "1:05".
    static func spoken(_ place: String) -> String {
        if place.hasPrefix("p. ") { return "page " + place.dropFirst(3) }
        if place.hasPrefix("at ") { return String(place.dropFirst(3)) }
        return place
    }
}

/// How a verdict's card reads: sage for a yes or a found value, terracotta for a no, plain sand when nothing was found.
private struct VerdictLook {
    let icon: NookIcon
    let tint: Color
    let fill: Color

    init(_ verdict: CheckResult.Verdict) {
        switch verdict {
        case .yes, .value: (icon, tint, fill) = (.circleCheck, Theme.found, Theme.sageFill)
        case .no: (icon, tint, fill) = (.circleX, Theme.accentText, Theme.selection)
        case .notFound: (icon, tint, fill) = (.circleMinus, Theme.textSecondary, Theme.surface)
        }
    }
}

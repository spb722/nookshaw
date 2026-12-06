import AppKit
import NookshawKit
import Observation
import SwiftUI

/// Ask your files: a question, the answer as it streams, its citations as links that open the file at the page, moment
/// or line, and the passages it was given. Stop (or Esc) cuts the answer short.
@Observable
final class AskModel {
    enum Phase: Equatable {
        case idle, searching, answering, done
        case failed(String)
    }

    var question = ""
    private(set) var phase = Phase.idle
    private(set) var streamed = ""
    private(set) var answer: AskAnswer?
    private(set) var passages: [AskPassage] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let actions: AIActions

    init(actions: AIActions) {
        self.actions = actions
    }

    var isRunning: Bool { phase == .searching || phase == .answering }

    func ask() {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning else { return }
        (streamed, answer, passages, phase) = ("", nil, [], .searching)
        task = Task { [weak self, actions] in
            let found = await actions.passages(for: question)
            guard let self, !Task.isCancelled else { return }
            passages = found
            phase = .answering
            let result = await actions.ask(question, passages: found) { [weak self] text in
                guard let self, phase == .answering else { return }
                streamed = text
            }
            switch result {
            case .success(let answer):
                self.answer = answer
                phase = .done
            case .failure(let failure):
                phase = .failed(failure.description)
            }
        }
    }

    /// Stop: the model stops within about a token; what came so far stays, marked stopped.
    func stop() {
        task?.cancel()
        // Stopped before the model began: nothing to show but the question.
        if phase == .searching { phase = .idle }
    }

    func passage(_ number: Int) -> AskPassage? {
        passages.first { $0.number == number }
    }
}

final class AskWindowController: AIWindowController {
    private(set) lazy var model = AskModel(actions: ai.actions)

    init(app: AppController, ai: AIController) {
        super.init(app: app, ai: ai, title: "Ask Your Files", size: NSSize(width: 620, height: 440))
    }

    override func makeContent() -> AnyView {
        AnyView(AskView(model: model, provider: { [weak ai] in ai?.providerLabel ?? "" }, open: { [weak self] passage in
            self?.open(passage)
        }, openFile: { path in
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }))
    }

    /// Opens the file a passage came from at its page, moment or line, as its source chip and citation marker do.
    func open(_ passage: AskPassage) {
        open(passage.placeHit, words: model.question)
    }

    /// Opens the window, with `question` in the field (asked at once when `ask`).
    func show(question: String? = nil, ask: Bool = false) {
        if let question { model.question = question }
        showWindow()
        if ask { model.ask() }
    }

    override func closing() {
        model.stop()
    }
}

/// Screen 35: the question in a pill with Ask, the answer set large with numbered markers, then each passage as a
/// source chip (cited ones on sand; the rest dimmed, "read, not cited"), and where it ran in the footer.
struct AskView: View {
    @Bindable var model: AskModel
    /// The chosen provider's label, shown while an answer streams or after one failed (a finished answer has its own).
    let provider: () -> String
    let open: (AskPassage) -> Void
    let openFile: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PillField("Ask a question about your files", text: $model.question, icon: .sparkles, size: .medium,
                      onSubmit: { model.ask() }) {
                if model.isRunning {
                    Button("Stop") { model.stop() }
                        .buttonStyle(.nook(.secondary))
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Ask") { model.ask() }
                        .buttonStyle(.nook(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.question.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(14)
            AIContentScroll {
                VStack(alignment: .leading, spacing: 20) {
                    content
                    if !model.passages.isEmpty, model.answer?.notFound != true {
                        sources
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 10)
                .padding(.bottom, 24)
                .textSelection(.enabled)
            }
            AIFooter(provider: model.answer?.provider ?? (model.phase == .idle ? nil : provider()),
                     stopped: model.answer?.stopped == true,
                     note: "Answers only from your files.")
        }
        .frame(minWidth: 420, minHeight: 240)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            Text("Nookshaw searches your files for the question, then answers only from what it finds, with links to "
                 + "where each fact came from.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case .searching:
            AIStatus(text: "Searching your files…", icon: .search)
        case .answering:
            if Ask.mayBeNotFound(model.streamed) {
                AIStatus(text: "Reading \(model.passages.count) passages…")
            } else {
                Text(model.streamed).font(Self.answerFont).lineSpacing(6)
            }
        case .failed(let why):
            AIProblem(text: why)
        case .done:
            if let answer = model.answer {
                if answer.notFound { notFound(answer) } else { answerText(answer) }
            }
        }
    }

    private static let answerFont = Font.system(size: 22)

    private func answerText(_ answer: AskAnswer) -> some View {
        var text = AttributedString()
        for part in answer.parts {
            switch part {
            case .text(let words):
                var parsed = (try? AttributedString(markdown: words,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(words)
                // Only the app-created citation runs may be interactive, including links using our own scheme.
                for run in parsed.runs where run.link != nil { parsed[run.range].link = nil }
                text += parsed
            case .citation(let citation):
                var link = AttributedString("\u{2009}" + Self.marker(citation.number))
                link.link = URL(string: "nookshaw-cite:\(citation.number)")
                link.foregroundColor = Theme.accentText
                link.baselineOffset = 4
                link.font = .system(size: 17, weight: .bold)
                text += link
            }
        }
        return Text(text)
            .font(Self.answerFont)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "nookshaw-cite",
                   let number = Int(url.absoluteString.dropFirst("nookshaw-cite:".count)),
                   let passage = model.passage(number) {
                    open(passage)
                }
                return .handled
            })
    }

    /// Plain numbered markers keep the citation link readable without a font-dependent filled-circle glyph.
    static func marker(_ number: Int) -> String { "[\(number)]" }

    private func notFound(_ answer: AskAnswer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Not found in your files")
                .font(.nookDisplay(22))
                .accessibilityAddTraits(.isHeader)
            if answer.lookedAt.isEmpty {
                Text("Search found nothing for this question.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            } else {
                Text("The closest files it looked at:").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                ForEach(answer.lookedAt, id: \.self) { path in
                    Button { openFile(path) } label: {
                        Label { Text((path as NSString).lastPathComponent) } icon: { Image(nook: .fileText).nookIcon(size: 12) }
                    }
                    .buttonStyle(.nook(.ghost, size: .small))
                }
            }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SOURCES")
                .font(.system(size: 12, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityLabel("Sources")
                .accessibilityAddTraits(.isHeader)
            ForEach(model.passages, id: \.number) { passage in
                let cited = model.answer?.citations.contains { $0.number == passage.number } == true
                SourceChip(passage: passage, cited: cited, help: Self.help(passage)) { open(passage) }
            }
        }
    }

    private static func help(_ passage: AskPassage) -> String {
        passage.passage.text.prefix(300) + (passage.passage.text.count > 300 ? "…" : "")
    }
}

/// One passage the answer was given: its number, the file's kind and name, and the page or moment, opening the file
/// there. An uncited passage is drawn dimmed, without the sand chip, and says "read, not cited".
private struct SourceChip: View {
    let passage: AskPassage
    let cited: Bool
    let help: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Text("\(passage.passage.number)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(cited ? Theme.accentText : Theme.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(cited ? Theme.selection : .clear))
                    .overlay(Circle().strokeBorder(cited ? .clear : Theme.divider, lineWidth: 1.5))
                Image(nook: AIFileTile.icon(for: passage.hit.kind)).nookIcon(size: 15)
                if cited {
                    Text(passage.passage.fileName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !passage.passage.place.isEmpty { NookTag(passage.passage.place) }
                    Image(nook: .arrowUpRight).nookIcon(size: 14)
                } else {
                    Text("\(passage.passage.fileName) · read, not cited")
                        .font(.system(size: 14))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(cited ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .selectableRow(isSelected: false)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(cited ? Theme.surface : .clear))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cited
            ? "Source \(passage.passage.number), \(passage.passage.fileName)"
                + (passage.passage.place.isEmpty ? "" : ", \(passage.passage.place)")
            : "\(passage.passage.fileName), read, not cited")
        .accessibilityHint("Opens the file there")
        .accessibilityAddTraits(.isButton)
    }
}

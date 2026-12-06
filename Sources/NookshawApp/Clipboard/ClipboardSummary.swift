import AppKit
import NookshawKit
import Observation
import SwiftUI

extension ClipboardController {
    /// An item's Summarize, only while AI is on. It goes through `AIActions`, so the AI switch and the power rules
    /// apply as they do to a file. Clips stay on the Mac: with a cloud provider it's disabled, saying why.
    func summaryItems(_ clip: ClipRecord) -> [NSMenuItem] {
        guard let ai = app.ai, ai.isOn else { return [] }
        if let refusal = ClipText.summaryRefusal(ai.config.provider) {
            let item = ActionMenuItem("Summarize (local model only)") {}
            item.isEnabled = false
            item.toolTip = refusal
            return [item]
        }
        return [ActionMenuItem("Summarize") { [weak self] in self?.summaryWindow(ai).summarize(clip) }]
    }

    private func summaryWindow(_ ai: AIController) -> ClipSummaryWindowController {
        if let made = ClipSummaryWindowController.shared { return made }
        let made = ClipSummaryWindowController(app: app, ai: ai)
        ClipSummaryWindowController.shared = made
        app.featureWindowsOpen.append { [weak made] in made?.isVisible == true }
        return made
    }
}

/// A clipboard item's summary as it streams. Logs never hold the item's text.
@Observable
final class ClipSummaryModel {
    enum Phase: Equatable {
        case idle, running, done
        case failed(String)
    }

    private(set) var title = ""
    private(set) var phase = Phase.idle
    private(set) var streamed = ""
    private(set) var progress: String?
    private(set) var summary: SummaryResult?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let actions: AIActions

    init(actions: AIActions) {
        self.actions = actions
    }

    var isRunning: Bool { phase == .running }

    func summarize(_ clip: ClipRecord) {
        stop()
        let title = ClipboardController.summaryTitle(clip)
        (self.title, streamed, progress, summary, phase) = (title, "", nil, nil, .running)
        log("clipboard: summarize a \(clip.kind.rawValue) item")
        task = Task { [weak self, actions] in
            let result = await actions.summarize(clip: clip, title: title, onProgress: { [weak self] step in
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
                log("clipboard: summary done (\(summary.noText ? "no text" : "\(summary.parts) parts"))")
            case .failure(let failure):
                phase = .failed(failure.description)
                log("clipboard: summary failed: \(failure.description)")
            }
        }
    }

    func stop() {
        task?.cancel()
    }
}

final class ClipSummaryWindowController: AIWindowController {
    /// One for the app, made on the first Summarize.
    static var shared: ClipSummaryWindowController?
    private(set) lazy var model = ClipSummaryModel(actions: ai.actions)

    init(app: AppController, ai: AIController) {
        super.init(app: app, ai: ai, title: "Summary", size: NSSize(width: 520, height: 380))
    }

    override func makeContent() -> AnyView {
        AnyView(ClipSummaryView(model: model))
    }

    func summarize(_ clip: ClipRecord) {
        showWindow()
        model.summarize(clip)
        setTitle("Summary of \(model.title)")
    }

    override func closing() {
        model.stop()
    }
}

struct ClipSummaryView: View {
    let model: ClipSummaryModel

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(16)
            // Full width, a band along the bottom like the AI windows' footers.
            AIFooter(provider: model.summary?.provider, stopped: model.summary?.stopped == true,
                     note: model.summary.map { $0.parts > 1 ? "Read in \($0.parts) parts" : nil } ?? nil)
        }
        .frame(minWidth: 420, minHeight: 280)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard").foregroundStyle(.secondary)
                Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if model.isRunning {
                    Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let progress = model.progress {
                        Label(progress, systemImage: "sparkles").foregroundStyle(.secondary)
                    }
                    if case .failed(let why) = model.phase {
                        Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    if let summary = model.summary, summary.noText {
                        Label(summary.text, systemImage: "text.page.slash").foregroundStyle(.secondary)
                    } else if let summary = model.summary {
                        Text(summary.text).font(.system(size: 14))
                    } else if !model.streamed.isEmpty {
                        Text(model.streamed).font(.system(size: 14))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
    }
}

import AppKit
import NookshawKit
import Observation
import SwiftUI

/// Smart rename's review: each file's old name → the suggested one, which the user can edit or untick. Nothing is
/// renamed until Rename is pressed, and then only the ticked ones; Undo puts the old names back.
@Observable
final class RenameModel {
    struct Row: Identifiable {
        let url: URL
        var newName = ""
        var ticked = false
        /// Still waiting for its suggestion.
        var suggesting = true
        /// The model gave nothing usable.
        var failed = false

        var id: String { url.path }
    }

    enum Phase: Equatable {
        case suggesting, review, renamed
        case failed(String)
    }

    var rows: [Row] = []
    private(set) var phase = Phase.review
    /// What the last Rename or Undo did.
    private(set) var outcome: Renamer.Outcome?
    private(set) var undone = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Which `suggest` is current: an older one's late results are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let actions: AIActions

    init(actions: AIActions) {
        self.actions = actions
    }

    var tickedCount: Int { rows.filter { $0.ticked && !$0.newName.isEmpty }.count }

    /// The primary button, counting the ticked files: "Rename 3 Files".
    var renameTitle: String { tickedCount == 1 ? "Rename 1 File" : "Rename \(tickedCount) Files" }

    func suggest(_ files: [URL]) {
        task?.cancel()
        rows = files.map { Row(url: $0) }
        (outcome, undone, phase) = (nil, false, .suggesting)
        generation += 1
        let current = generation
        task = Task { [weak self, actions] in
            let result = await actions.suggestNames(files) { [weak self] url, name in
                guard let self, current == generation, !Task.isCancelled,
                      let index = rows.firstIndex(where: { $0.url == url }) else { return }
                rows[index].suggesting = false
                rows[index].failed = name == nil
                rows[index].newName = name ?? ""
                rows[index].ticked = name != nil && name != url.lastPathComponent
            }
            guard let self, current == generation else { return }
            switch result {
            case .success:
                for index in rows.indices where rows[index].suggesting { rows[index].suggesting = false }
                phase = .review
            case .failure(let failure):
                phase = .failed(failure.description)
            }
        }
    }

    func stop() {
        task?.cancel()
    }

    /// Renames the ticked rows: the user's confirmation.
    func rename() {
        let requests = rows.filter { $0.ticked && !$0.newName.isEmpty }
            .map { Renamer.Request(url: $0.url, newName: $0.newName) }
        guard !requests.isEmpty else { return }
        switch actions.applyRenames(requests) {
        case .success(let outcome):
            self.outcome = outcome
            phase = .renamed
        case .failure(let failure):
            phase = .failed(failure.description)
        }
    }

    func undo() {
        guard let batch = outcome?.batch else { return }
        switch actions.undoRenames(batch: batch) {
        case .success(let outcome):
            self.outcome = outcome
            undone = true
        case .failure(let failure):
            phase = .failed(failure.description)
        }
    }
}

final class RenameWindowController: AIWindowController {
    private(set) lazy var model = RenameModel(actions: ai.actions)

    init(app: AppController, ai: AIController) {
        super.init(app: app, ai: ai, title: "Suggest Names", size: NSSize(width: 680, height: 400))
    }

    override func makeContent() -> AnyView {
        AnyView(RenameView(model: model, provider: { [weak ai] in ai?.providerLabel ?? "" },
                           close: { [weak self] in self?.close() }))
    }

    /// Suggestions for `files`, for review.
    func suggest(_ files: [URL]) {
        showWindow()
        setTitle(files.count == 1 ? "Suggest a Name" : "Suggest Names for \(files.count) Files")
        model.suggest(files)
    }

    override func closing() {
        model.stop()
    }
}

/// Screen 39: "New names for n files", each row's tick, old name (struck through while ticked) → the editable new one,
/// and a footer that says nothing is renamed until you confirm, with "Rename n Files" counting the ticks. After Rename,
/// what was renamed or skipped, with Undo.
struct RenameView: View {
    @Bindable var model: RenameModel
    /// Which model suggests the names, as every AI result says.
    let provider: () -> String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIContentScroll {
                VStack(alignment: .leading, spacing: 16) {
                    if model.phase == .renamed, let outcome = model.outcome {
                        done(outcome)
                    } else {
                        review
                    }
                    if case .failed(let why) = model.phase {
                        AIProblem(text: why)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 26)
                .padding(.bottom, 20)
            }
            footer
        }
        .frame(minWidth: 480, minHeight: 240)
    }

    @ViewBuilder private var footer: some View {
        if model.phase == .renamed, model.outcome != nil {
            AIFooter(provider: provider()) {
                if !model.undone { Button("Undo") { model.undo() }.buttonStyle(.nook(.secondary)) }
                Button("Done") { close() }
                    .buttonStyle(.nook(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            AIFooter(provider: provider(), note: model.phase == .suggesting ? "Suggesting…"
                                                : "Nothing is renamed until you confirm.") {
                Button("Cancel") {
                    model.stop()
                    close()
                }
                .buttonStyle(.nook(.ghost))
                .keyboardShortcut(.cancelAction)
                Button(model.renameTitle) { model.rename() }
                    .buttonStyle(.nook(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.tickedCount == 0 || model.phase == .suggesting)
            }
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            NookPanelHeader(model.rows.count == 1 ? "A new name for 1 file" : "New names for \(model.rows.count) files",
                            subtitle: "Untick or edit any name. Files stay in their folders, and Undo puts the old "
                                + "names back.", titleSize: 28)
            VStack(alignment: .leading, spacing: 0) {
                ForEach($model.rows) { $row in
                    RenameRow(row: $row)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
        }
    }

    private func done(_ outcome: Renamer.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            NookPanelHeader(model.undone
                            ? "Put \(outcome.renamed.count) \(outcome.renamed.count == 1 ? "name" : "names") back"
                            : "Renamed \(outcome.renamed.count) \(outcome.renamed.count == 1 ? "file" : "files")",
                            titleSize: 28)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(outcome.renamed, id: \.to) { moved in
                    HStack(spacing: 12) {
                        Text(moved.from.lastPathComponent)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1).truncationMode(.middle)
                        Image(nook: .arrowRight).nookIcon(size: 13).foregroundStyle(Theme.accent)
                        Text(moved.to.lastPathComponent)
                            .fontWeight(.semibold)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 13))
                    .padding(.vertical, 10)
                }
                ForEach(outcome.skipped, id: \.url) { skipped in
                    Label { Text("\(skipped.url.lastPathComponent): skipped, \(skipped.reason)") } icon: {
                        Image(nook: .info).nookIcon(size: 13)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.danger)
                    .padding(.vertical, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
        }
    }
}

/// One file: the tick, the old name, → and the new name in a pill the user can edit.
private struct RenameRow: View {
    @Binding var row: RenameModel.Row
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $row.ticked)
                .toggleStyle(.nookCheckbox(showsLabel: false))
                .disabled(row.suggesting || row.newName.isEmpty)
                .accessibilityLabel("Rename \(row.url.lastPathComponent)")
            Text(row.url.lastPathComponent)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .strikethrough(row.ticked && !row.newName.isEmpty, color: Theme.divider)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: 230, alignment: .leading)
                .help(row.url.lastPathComponent)
            Image(nook: .arrowRight).nookIcon(size: 14).foregroundStyle(Theme.accent).accessibilityHidden(true)
            if row.suggesting {
                ProgressView().controlSize(.small)
                Spacer(minLength: 0)
            } else if row.failed && row.newName.isEmpty {
                Text("No suggestion").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
            } else {
                TextField("New name", text: $row.newName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .focused($editing)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Pill().fill(Theme.surfaceRaised))
                    .overlay(Pill().strokeBorder(editing ? Theme.focus : .clear, lineWidth: 2))
                    .onChange(of: row.newName) { _, name in if !name.isEmpty { row.ticked = true } }
                    .accessibilityLabel("New name for \(row.url.lastPathComponent)")
            }
        }
        .padding(.vertical, 10)
    }
}

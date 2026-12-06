import AppKit
import NookshawKit
import SwiftUI

/// Settings → Folders → Add Folders…: a sheet like onboarding's folder step. It lists the usual folders that aren't
/// searched yet and any other folder you choose, each with what's in it, how long its first pass takes and its
/// subfolders; nothing changes until Add. With nothing left to suggest, it starts from the open panel.
///
/// With `code`, Settings → Code's: folders for code search, each opening to its repos, with how long reading them
/// takes and how much room their index needs.
final class AddFoldersController {
    private unowned let app: AppController
    private(set) var choices: FolderChoices?
    private var sheet: NSWindow?
    let code: Bool
    /// The folders changed (Settings refreshes its list).
    var onAdded: () -> Void = {}

    init(app: AppController, code: Bool = false) {
        self.app = app
        self.code = code
    }

    var isOpen: Bool { choices != nil }

    func begin(on window: NSWindow?) {
        guard choices == nil else { return }
        let settings = app.model.settings
        let selection = code
            ? FolderSelection(skipped: settings.codeExcluded.map(\.path), kept: settings.codeRoots.map(\.path))
            : FolderSelection(skipped: settings.excludedFolders.map(\.path), kept: settings.roots.map(\.path))
        let suggestions = (code ? CodeFolders.candidates(searched: settings.roots) : OnboardingState.candidates())
            .filter { !selection.isSearched($0.path) }
        let choices = FolderChoices(rows: suggestions, selection: selection, types: code ? [] : settings.excludedTypes,
                                    code: code)
        self.choices = choices
        // Snapshot runs never put an open panel on screen (-debugChoices picks folders instead).
        guard suggestions.isEmpty, !AppController.offscreen else { return present(choices, on: window) }
        app.pickFolders(for: window) { [weak self] picked in
            guard let self else { return }
            guard !picked.isEmpty else {
                self.choices = nil
                return
            }
            choices.add(picked, open: true)
            present(choices, on: window)
        }
    }

    private func present(_ choices: FolderChoices, on window: NSWindow?) {
        let view = AddFoldersView(choices: choices,
                                  pick: { [weak self] in self?.pick() },
                                  cancel: { [weak self] in self?.end() },
                                  add: { [weak self] in self?.add() })
        let controller = NSHostingController(rootView: view.nookWindow())
        controller.safeAreaRegions = []   // the hidden titlebar adds no inset; the view pads itself
        let sheet = NSWindow(contentViewController: controller)
        sheet.styleMask = [.titled]
        sheet.applyNookTitledChrome()
        sheet.title = code ? "Code Folders" : "Add Folders"
        self.sheet = sheet
        choices.startEstimates()
        log("add folders: \(choices.rows.count) to choose from")
        guard !AppController.offscreen else { return }   // snapshot runs draw it without showing it
        if let window, window.isVisible { window.beginSheet(sheet) } else { app.present(sheet) }
    }

    private func pick() {
        app.pickFolders(for: sheet) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.choices?.add(picked, open: true)
        }
    }

    func add() {
        guard let choices else { return }
        log("add \(code ? "code " : "")folders: \(choices.roots.map { tildePath($0.path) })"
            + (choices.skipped.isEmpty ? "" : " minus \(choices.skipped.map { tildePath($0.path) })"))
        if code {
            app.applyCodeFolders(choices.roots, excluded: choices.skipped)
        } else {
            app.applyFolders(choices.roots, excluded: choices.skipped)
        }
        end()
        onAdded()
    }

    func end() {
        if let sheet {
            if let parent = sheet.sheetParent { parent.endSheet(sheet) } else { sheet.close() }
        }
        sheet = nil
        choices = nil
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(sheet, to: url)
    }
}

/// The sheet: a display-font title, the folder list (a folder picked opens to its subfolders), then a sand footer
/// with the total and "Add 2 Folders", off until something would change.
private struct AddFoldersView: View {
    let choices: FolderChoices
    let pick: () -> Void
    let cancel: () -> Void
    let add: () -> Void
    /// The list's own height, the scroll view's and the sheet's: the sheet fits its folders, within its bounds.
    @State private var listHeight: CGFloat = 0
    @State private var scrollHeight: CGFloat = 0
    @State private var sheetHeight: CGFloat = 0

    private static let heights: ClosedRange<CGFloat> = 320...540

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                if choices.code {
                    NookPanelHeader("Search your code",
                                    subtitle: "Pick the folders that hold your projects; open one to pick among its "
                                        + "repos. Nookshaw reads each once, then what changes. Code is searched on its "
                                        + "own: type code: in the search panel.",
                                    titleSize: 30)
                } else {
                    NookPanelHeader("Add folders to search",
                                    subtitle: "Nookshaw reads a new folder once, then keeps up with what changes in "
                                        + "it. Open a folder to pick some of its subfolders.",
                                    titleSize: 30)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        FolderList(choices: choices, addTitle: "Choose Another Folder…", add: pick)
                        if choices.code { CodeFolderNote().padding(.top, 8) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrollHeight = $0 }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 16)
            HStack(spacing: 10) {
                Text(summary)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button("Cancel", action: cancel)
                    .buttonStyle(.nook(.ghost))
                    .keyboardShortcut(.cancelAction)
                Button(addTitle, action: add)
                    .buttonStyle(.nook(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!choices.changesSomething)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(Theme.surface)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
        .frame(width: 600, height: fittedHeight)
    }

    /// Everything but the list (title, footer, padding) plus the list, so there's no empty band above the footer.
    private var fittedHeight: CGFloat {
        let wanted = sheetHeight - scrollHeight + listHeight
        return min(max(wanted, Self.heights.lowerBound), Self.heights.upperBound)
    }

    /// "Add 2 Folders"; plain "Add" when what changes is only what's skipped.
    private var addTitle: String {
        let count = choices.addedCount
        return count == 0 ? "Add" : "Add \(count) \(count == 1 ? "Folder" : "Folders")"
    }

    /// "2 folders · 1,260 files · first pass ≈ 40 s"
    private var summary: String {
        guard choices.changesSomething else { return "Check the folders to add" }
        guard choices.estimatesDone else { return "Looking at the folders…" }
        let count = choices.addedCount, files = choices.totalFiles
        var parts = ["\(count) \(count == 1 ? "folder" : "folders")",
                     "\(files.formatted()) \(files == 1 ? "file" : "files")",
                     "first pass \(approximately(choices.totalSeconds))"]
        if choices.code {
            parts.append("index ≈ \(roughBytes(choices.totalBytes))")
        } else if choices.totalLaterSeconds >= 30 {
            parts.append("+ \(roughDuration(choices.totalLaterSeconds)) for long files")
        }
        return parts.joined(separator: " · ")
    }
}

/// What code search leaves out, under a list of code folders.
struct CodeFolderNote: View {
    var body: some View {
        Label {
            Text("Code search reads source files, notebooks and a repo's own docs. It skips what git ignores, vendored "
                 + "and generated code, data files, and anything that looks like a key or a password.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(nook: .info).nookIcon(size: 11)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

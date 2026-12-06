import AppKit
import NookshawKit
import Observation
import SwiftUI

/// The folder list onboarding and Settings share: folders with what's in them and how long their first pass takes,
/// each with its subfolders one level down (biggest first), and what's chosen and skipped (`FolderSelection`). A
/// folder can be searched whole, without some of its subfolders, or only for some of them. Nothing applies here:
/// onboarding's Continue and Settings' Add hand over `roots` and `skipped`, all at once.
@Observable
final class FolderChoices {
    private(set) var rows: [URL]
    private(set) var selection: FolderSelection
    /// File types to skip (onboarding sets them here; the estimates leave them out).
    private(set) var types: [String]
    private(set) var estimates: [String: FolderEstimate] = [:]
    /// Folders showing their subfolders.
    var expanded: Set<String> = []
    /// What became of the folders picked last, when it wasn't what was asked ("searched already").
    private(set) var note: String?
    /// Folders for code search: their estimates are what code search reads there, with the room its index takes.
    let code: Bool
    @ObservationIgnored private let initial: FolderSelection
    /// Each row's latest estimate run: an answer from an earlier one (before what's skipped changed) is dropped.
    @ObservationIgnored private var runs: [String: Int] = [:]
    @ObservationIgnored private var run = 0
    /// The estimate helpers started for this list: stopped when it goes (onboarding done, Add Folders closed), since a
    /// big folder can keep one walking for minutes.
    @ObservationIgnored private var helpers: [Process] = []

    init(rows: [URL], selection: FolderSelection, types: [String], code: Bool = false) {
        self.rows = rows
        self.selection = selection
        self.types = types
        self.code = code
        initial = selection
        // A folder with some of its subfolders chosen or skipped starts open, so it shows which.
        expanded = Set(rows.map(\.path).filter { row in
            (selection.chosen + selection.skipped).contains { FolderSelection.parent($0) == row }
        })
    }

    deinit {
        for helper in helpers where helper.isRunning { helper.terminate() }
    }

    /// Estimates the rows that have none yet. They read the folders, so macOS may ask for access: only from a step
    /// that says so.
    func startEstimates() {
        estimate(rows.filter { runs[$0.path] == nil })
    }

    var estimatesDone: Bool { rows.allSatisfy { estimates[$0.path] != nil } }

    // MARK: Checkboxes

    func mark(_ row: URL) -> FolderSelection.Mark { selection.mark(row.path) }

    func isSearched(_ path: String) -> Bool { selection.isSearched(path) }

    /// A folder's checkbox: a click on a mixed one takes all of it.
    func toggle(_ row: URL) {
        note = nil
        selection.setFolder(row.path, on: mark(row) != .on)
    }

    func toggle(subfolder path: String) {
        note = nil
        selection.setSubfolder(path, on: !selection.isSearched(path))
    }

    func toggleExpanded(_ row: URL) {
        if expanded.contains(row.path) { expanded.remove(row.path) } else { expanded.insert(row.path) }
    }

    // MARK: Folders picked in the open panel

    /// Add Folder…: a folder that's listed (or a subfolder of one, which opens) gets checked; any other is listed as
    /// a new folder, checked, unless it's searched already (a note says as part of what). With `open`, a new folder
    /// shows its subfolders as soon as they're counted (Settings' Add Folders, D14).
    func add(_ picked: [URL], open: Bool = false) {
        note = nil
        var fresh: [URL] = []
        for folder in picked {
            let path = folder.path
            if rows.contains(where: { $0.path == path }) {
                selection.setFolder(path, on: true)
            } else if let row = rows.first(where: { $0.path == FolderSelection.parent(path) }) {
                selection.setSubfolder(path, on: true)
                expanded.insert(row.path)
            } else if selection.isSearched(path) {
                let by = selection.searchedAs(path)
                note = "“\(folder.lastPathComponent)” is searched already"
                    + (by == nil || by == path ? "." : ", as part of “\((by! as NSString).lastPathComponent)”.")
            } else {
                rows.append(folder)
                selection.setFolder(path, on: true)
                if open { expanded.insert(path) }
                fresh.append(folder)
            }
        }
        estimate(fresh)
    }

    /// Skip a Folder…: a folder that's listed (or a subfolder of one, which opens) gets unchecked; one deeper is
    /// skipped inside the folders that search it, whose estimates run again.
    func skip(_ picked: [URL]) {
        note = nil
        var deeper: [String] = []
        for folder in picked {
            let path = folder.path
            if rows.contains(where: { $0.path == path }) {
                selection.setFolder(path, on: false)
            } else if let row = rows.first(where: { $0.path == FolderSelection.parent(path) }) {
                selection.setSubfolder(path, on: false)
                expanded.insert(row.path)
            } else if selection.isSearched(path) {
                selection.setSubfolder(path, on: false)
                deeper.append(path)
            } else {
                note = "“\(folder.lastPathComponent)” isn't searched anyway."
            }
        }
        estimate(rows.filter { row in deeper.contains { FolderSelection.isInside($0, row.path) } })
    }

    func unskip(_ path: String) {
        note = nil
        selection.unskip(path)
        if !rows.contains(where: { $0.path == FolderSelection.parent(path) }) {
            estimate(rows.filter { FolderSelection.isInside(path, $0.path) })
        }
    }

    /// File types to skip, as typed ("heic, txt"); every estimate runs again when they change.
    func setTypes(_ text: String) {
        let types = IndexOptions.extensions(text).sorted()
        guard types != self.types else { return }
        self.types = types
        estimate(rows)
    }

    // MARK: The result

    /// The folders to search, without those another one covers.
    var roots: [URL] { selection.folders.map(AppSettings.folderURL) }

    /// The folders to skip, without those that have nothing around them to be skipped from.
    var skipped: [URL] { selection.effectiveSkips.map(AppSettings.folderURL) }

    /// Something would change (Settings' Add is off until it does).
    var changesSomething: Bool {
        Set(selection.folders) != Set(initial.folders) || Set(selection.effectiveSkips) != Set(initial.effectiveSkips)
    }

    /// What a row adds to indexing: the first pass (`seconds`) and the rest of its long files after it (`later`).
    struct Part {
        var seconds = 0.0
        var later = 0.0
        var bytes = 0.0
        var files: [FileKind: Int] = [:]

        mutating func add(_ estimate: FolderEstimate, _ sign: Double = 1) {
            seconds += sign * estimate.seconds
            later += sign * estimate.laterSeconds
            bytes += sign * estimate.bytes
            for (kind, count) in estimate.files { files[kind, default: 0] += Int(sign) * count }
        }
    }

    /// What a row adds: all of it but its unchecked subfolders, or just its checked ones.
    func searchedPart(of row: URL) -> Part? {
        guard let estimate = estimates[row.path] else { return nil }
        guard selection.isSearched(row.path) else {
            var part = Part()
            for subfolder in estimate.subfolders where selection.isSearched(subfolder.folder) { part.add(subfolder) }
            return part
        }
        // Inside another listed folder that searches it: counted there.
        if rows.contains(where: { other in
            other.path != row.path && FolderSelection.isInside(row.path, other.path) && selection.isSearched(other.path)
                && FolderSelection.isSearched(row.path, folders: [other.path], skipped: selection.skipped)
        }) {
            return Part()
        }
        var part = Part()
        part.add(estimate)
        for subfolder in estimate.subfolders where !selection.isSearched(subfolder.folder) { part.add(subfolder, -1) }
        return Part(seconds: max(0, part.seconds), later: max(0, part.later), bytes: max(0, part.bytes),
                    files: part.files.filter { $0.value > 0 })
    }

    /// How many folders Add would start searching: "Add 2 Folders". A new folder with some subfolders unchecked counts
    /// as the subfolders still checked, as the list shows it.
    var addedCount: Int {
        Set(selection.folders).subtracting(initial.folders).reduce(0) { count, folder in
            guard let subfolders = estimates[folder]?.subfolders.map(\.folder),
                  subfolders.contains(where: { !selection.isSearched($0) }) else { return count + 1 }
            return count + max(1, subfolders.filter { selection.isSearched($0) }.count)
        }
    }

    /// The files in what's checked, for the footer's total.
    var totalFiles: Int {
        rows.reduce(0) { $0 + (searchedPart(of: $1)?.files.values.reduce(0, +) ?? 0) }
    }

    var totalSeconds: Double {
        rows.reduce(0) { $0 + (searchedPart(of: $1)?.seconds ?? 0) }
    }

    /// Code search: about how much room the code index takes for what's checked.
    var totalBytes: Double {
        rows.reduce(0) { $0 + (searchedPart(of: $1)?.bytes ?? 0) }
    }

    /// The rest of the long PDFs and documents, after the first pass.
    var totalLaterSeconds: Double {
        rows.reduce(0) { $0 + (searchedPart(of: $1)?.later ?? 0) }
    }

    // MARK: Estimates

    /// Runs the estimates of `folders` in the helper. Skipped subfolders of a listed folder still count there (the
    /// list shows them, unchecked, with their size); deeper skips and the folders searched already are left out.
    private func estimate(_ folders: [URL]) {
        guard !folders.isEmpty else { return }
        run += 1
        let run = self.run
        for folder in folders {
            runs[folder.path] = run
            estimates[folder.path] = nil
        }
        let left = selection.kept + selection.skipped.filter { skip in
            !rows.contains { $0.path == FolderSelection.parent(skip) }
        }
        helpers.removeAll { !$0.isRunning }
        let helper = Estimates.run(folders, excluded: left.map(AppSettings.folderURL), types: types,
                                   code: code) { [weak self] estimate in
            guard let self, runs[estimate.folder] == run else { return }
            estimates[estimate.folder] = estimate
        }
        if let helper { helpers.append(helper) }
    }
}

// MARK: Views

/// The folders on a sand card, each with a checkbox, what's in it and how long its first pass takes, opening to its
/// subfolders; then a button that adds another folder, and a note when a folder picked didn't change anything.
struct FolderList: View {
    let choices: FolderChoices
    let addTitle: String
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !choices.rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(choices.rows, id: \.path) { row in
                        FolderRow(choices: choices, row: row)
                    }
                }
                .padding(.top, -1)   // every row draws a hairline above itself; the card hides the first one
                .clipped()
                .padding(.horizontal, Theme.space(4))
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
            }
            Button(action: add) {
                Label { Text(addTitle) } icon: { Image(nook: .plus).nookIcon(size: 12) }
            }
            .buttonStyle(.nook(.secondary))
            if let note = choices.note {
                Label { Text(note) } icon: { Image(nook: .info).nookIcon(size: 11) }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FolderRow: View {
    let choices: FolderChoices
    let row: URL
    @State private var showAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let laterHelp = "The first pass takes this long. Long PDFs and documents get their first pages in it, "
        + "and the rest afterwards, once everything else is in."
    static let codeHelp = "How long reading this code takes, once, and about how much room its index needs. After "
        + "that, only what changes is read again."

    /// Subfolders shown before "Show N more".
    private static let shortList = 8

    var body: some View {
        let estimate = choices.estimates[row.path]
        let mark = choices.mark(row)
        let subfolders = estimate?.subfolders ?? []
        let open = choices.expanded.contains(row.path) && !subfolders.isEmpty
        VStack(spacing: 0) {
            CardRow(verticalPadding: 14) {
                header(estimate, mark: mark, canOpen: !subfolders.isEmpty, open: open)
            }
            if open {
                ForEach(showAll ? subfolders : Array(subfolders.prefix(Self.shortList))) { subfolder in
                    SubfolderRow(choices: choices, subfolder: subfolder)
                }
                if !showAll, subfolders.count > Self.shortList {
                    CardRow(verticalPadding: 6) {
                        Button("Show \(subfolders.count - Self.shortList) more") { showAll = true }
                            .buttonStyle(.nook(.ghost, size: .small))
                            .padding(.leading, 58)
                    }
                }
            }
        }
    }

    private func header(_ estimate: FolderEstimate?, mark: FolderSelection.Mark, canOpen: Bool,
                        open: Bool) -> some View {
        // Off, a folder shows all it holds (what checking it would take); else what's searched of it.
        let part = mark == .off ? estimate.map { estimate -> FolderChoices.Part in
            var part = FolderChoices.Part()
            part.add(estimate)
            return part
        } : choices.searchedPart(of: row)
        return HStack(spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { choices.toggleExpanded(row) }
            } label: {
                Image(nook: .chevronRight)
                    .nookIcon(size: 11)
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 14, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(canOpen ? 1 : 0)
            .disabled(!canOpen)
            .help(open ? "Hide its subfolders" : "Choose among its subfolders")
            .accessibilityLabel(open ? "Hide the subfolders of \(row.lastPathComponent)"
                                : "Show the subfolders of \(row.lastPathComponent)")
            Checkbox(mark: mark, label: row.lastPathComponent) { choices.toggle(row) }
            FolderTile(size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.lastPathComponent)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                if let estimate, estimate.failed {
                    Text("Couldn't look inside it; it can still be searched.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                } else if let estimate, !estimate.readable {
                    HStack(spacing: 6) {
                        Text("macOS isn't letting Nookshaw read it.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.danger)
                        Button("Allow in Settings…", action: openFolderPrivacySettings)
                            .buttonStyle(.nook(.ghost, size: .small))
                    }
                } else if let part, !part.files.isEmpty {
                    KindCounts(counts: part.files)
                } else {
                    Text(estimate == nil ? tildePath(row.path)
                         : estimate!.files.isEmpty ? (choices.code ? "No code here" : "Nothing to search here yet")
                         : "Nothing to search in the subfolders checked")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let estimate {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(estimate.files.isEmpty ? "—" : approximately(part?.seconds ?? 0))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(mark == .off ? Theme.textSecondary : Theme.text)
                    if choices.code, let bytes = part?.bytes, bytes > 0 {
                        Text(roughBytes(bytes))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    } else if let later = part?.later, later >= 30 {
                        Text("+ \(roughDuration(later)) later")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .help(choices.code ? Self.codeHelp : Self.laterHelp)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { choices.toggle(row) }
        .accessibilityElement(children: .contain)
    }
}

/// A subfolder under its folder: checkbox, name, how many files and how long they take.
private struct SubfolderRow: View {
    let choices: FolderChoices
    let subfolder: FolderEstimate

    var body: some View {
        let on = choices.isSearched(subfolder.folder)
        let name = (subfolder.folder as NSString).lastPathComponent
        let files = subfolder.files.values.reduce(0, +)
        CardRow(verticalPadding: 12) {
            HStack(spacing: 10) {
                Checkbox(mark: on ? .on : .off, label: name) { choices.toggle(subfolder: subfolder.folder) }
                Image(nook: .folder)
                    .nookIcon(size: 17, weight: .regular)
                    .foregroundStyle(Theme.text)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                Text("\(files.formatted()) \(files == 1 ? "file" : "files") · " + approximately(subfolder.seconds)
                     + (choices.code ? " · \(roughBytes(subfolder.bytes))"
                        : subfolder.laterSeconds >= 30 ? " + \(roughDuration(subfolder.laterSeconds)) later" : ""))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .opacity(on ? 1 : 0.7)
                    .help(KindCounts(counts: subfolder.files).description + ". "
                          + (choices.code ? FolderRow.codeHelp : FolderRow.laterHelp))
            }
            .padding(.leading, 24)
            .contentShape(Rectangle())
            .onTapGesture { choices.toggle(subfolder: subfolder.folder) }
        }
    }
}

/// A folder on a sage tile, as folders are drawn in Settings and onboarding.
struct FolderTile: View {
    var size: CGFloat = 40

    var body: some View {
        Image(nook: .folder)
            .nookIcon(size: size * 0.5)
            .foregroundStyle(Theme.found)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(Theme.sageFill))
            .accessibilityHidden(true)
    }
}

/// A checkbox that can also show "some of it" (a folder with only some of its subfolders searched), drawn as the
/// kit's `NookCheckboxMark` with a dash for "some". A click asks for the change; what it shows always comes from the
/// model.
struct Checkbox: View {
    let mark: FolderSelection.Mark
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(MarkBox(mark: mark))
            .accessibilityRepresentation {
                Toggle(label, sources: sources, isOn: \.self).toggleStyle(.checkbox)
            }
    }

    /// What VoiceOver reads the mark from: one value, or one of each for "some of it". Setting it asks once.
    private var sources: [Binding<Bool>] {
        let values: [Bool] = switch mark {
        case .on: [true]
        case .mixed: [true, false]
        case .off: [false]
        }
        return values.indices.map { index in
            Binding(get: { values[index] }, set: { _ in if index == 0 { action() } })
        }
    }
}

private struct MarkBox: ButtonStyle {
    let mark: FolderSelection.Mark

    func makeBody(configuration: Configuration) -> some View {
        let shown: NookCheckboxMark.Mark = switch mark {
        case .on: .on
        case .mixed: .mixed
        case .off: .off
        }
        return NookCheckboxMark(shown, pressed: configuration.isPressed)
    }
}

import AppKit
import NookshawKit
import SwiftUI

/// The Duplicates window: what to scan and how strict look-alikes are, Scan or Cancel with the progress, then the
/// groups with what to keep, and Move to Trash for what's ticked.
struct DuplicatesView: View {
    @Bindable var duplicates: DuplicatesController

    var body: some View {
        VStack(spacing: 0) {
            DuplicatesHeader(duplicates: duplicates)
                .padding(.leading, 70)
                .padding(.horizontal, Theme.space(4))
                .padding(.vertical, Theme.space(3))
            Rectangle().fill(Theme.divider).frame(height: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if duplicates.phase == .finished, duplicates.report?.groups.isEmpty == false || duplicates.trashResult != nil {
                Rectangle().fill(Theme.divider).frame(height: 1)
                DuplicatesFooter(duplicates: duplicates)
                    .padding(.horizontal, Theme.space(4))
                    .padding(.vertical, Theme.space(3))
                    .background(Theme.surface)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 620, minHeight: 420)
        .nookWindow()
    }

    @ViewBuilder private var content: some View {
        switch duplicates.phase {
        case .idle:
            DuplicatesMessage(icon: .copy,
                              title: "Find copies among the files Nookshaw has indexed",
                              detail: "Exact copies are files with the same bytes. Look-alikes are pictures (and short "
                                + "documents) whose meaning is almost the same, from what the index already knows: "
                                + "nothing is read again and no AI model runs. Nothing is changed until you tick "
                                + "files and confirm, and they only go to the Trash.")
        case .scanning:
            DuplicatesProgressView(duplicates: duplicates)
        case .cancelled:
            DuplicatesMessage(icon: .circleX, title: "Scan cancelled",
                              detail: "Nothing was changed. Press Scan Again to start again.")
        case .failed(let why):
            DuplicatesMessage(icon: .info, title: "Couldn't scan", detail: why)
        case .finished:
            if let report = duplicates.report, !report.groups.isEmpty {
                DuplicatesList(duplicates: duplicates, report: report)
            } else {
                DuplicatesMessage(icon: .circleCheck,
                                  title: duplicates.trashResult == nil ? "No duplicates found"
                                      : "No duplicates left",
                                  detail: "No copies or look-alikes in \(duplicates.scopeTitle)"
                                      + (duplicates.report.map { " among \($0.candidateCount) files." } ?? "."))
            }
        }
    }
}

/// Scope, strictness and Scan / Cancel.
private struct DuplicatesHeader: View {
    @Bindable var duplicates: DuplicatesController

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.space(3)) {
                scopeMenu
                kindsMenu
                thresholdControl
                Spacer(minLength: 0)
                scanButton
            }
            VStack(alignment: .leading, spacing: Theme.space(2)) {
                HStack(spacing: Theme.space(2)) {
                    scopeMenu
                    kindsMenu
                    Spacer(minLength: 0)
                    scanButton
                }
                thresholdControl
            }
        }
        .disabled(duplicates.moving)
    }

    private var scopeMenu: some View {
        Menu {
            Picker("Folder", selection: $duplicates.folder) {
                Text("All Folders").tag(String?.none)
                ForEach(duplicates.connectedRoots, id: \.path) { root in
                    Text(root.lastPathComponent).tag(Optional(root.path))
                }
                if let folder = duplicates.folder, !duplicates.connectedRoots.contains(where: { $0.path == folder }) {
                    Text(URL(fileURLWithPath: folder).lastPathComponent).tag(Optional(folder))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Choose…") { chooseFolder() }
        } label: {
            HStack(spacing: Theme.space(2)) {
                Image(nook: .folder).nookIcon()
                Text(duplicates.folder.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "All Folders")
                    .lineLimit(1).truncationMode(.middle)
                Image(nook: .chevronsUpDown).nookIcon(size: 12)
            }
            .foregroundStyle(Theme.text)
        }
        .menuStyle(.button)
        .buttonStyle(.nook(.ghost))
        .background(Pill().fill(Theme.surfaceRaised))
        .fixedSize()
        .help(duplicates.folder.map { tildePath($0) } ?? "Every folder Nookshaw searches")
        .accessibilityLabel("Scan folder")
    }

    private var thresholdControl: some View {
        HStack(spacing: Theme.space(2)) {
            Text("Look-alikes").foregroundStyle(Theme.textSecondary)
            NookSlider("Look-alike threshold", value: Binding(get: { Double(duplicates.threshold) },
                                  set: { duplicates.threshold = Float(($0 * 100).rounded() / 100) }),
                       in: DuplicateSettings.sliderRange, step: 0.01,
                       valueText: { String(format: "%.2f", $0) })
            .frame(width: 150)
            .help("How alike two pictures must be, from similar to same. Changes apply to the next scan.")
            Text(String(format: "%.2f", duplicates.threshold))
                .fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 12))
        .fixedSize()
    }

    @ViewBuilder private var scanButton: some View {
        if duplicates.isScanning {
            Button("Cancel") { duplicates.cancel() }
                .buttonStyle(.nook(.secondary))
                .keyboardShortcut(.cancelAction)
        } else {
            Button { duplicates.scan() } label: {
                Label { Text(duplicates.phase == .idle ? "Scan" : "Scan Again") } icon: { Image(nook: .refreshCw).nookIcon() }
            }
            .buttonStyle(.nook(.secondary))
            .keyboardShortcut(.defaultAction)
        }
    }

    private var kindsMenu: some View {
        Menu {
            ForEach(FileKind.allCases.filter { DuplicatesController.allKinds.contains($0) }, id: \.self) { kind in
                Toggle(DuplicatesKinds.title(kind), isOn: Binding(
                    get: { duplicates.kinds.contains(kind) },
                    set: { on in
                        if on { duplicates.kinds.insert(kind) } else { duplicates.kinds.remove(kind) }
                    }))
            }
        } label: {
            HStack(spacing: Theme.space(2)) {
                Text(duplicates.kinds == DuplicatesController.allKinds ? "All Kinds"
                     : duplicates.kinds.isEmpty ? "No Kinds" : "\(duplicates.kinds.count) Kinds")
                Image(nook: .chevronDown).nookIcon(size: 12)
            }
            .foregroundStyle(Theme.text)
        }
        .menuStyle(.button)
        .buttonStyle(.nook(.ghost))
        .background(Pill().fill(Theme.surfaceRaised))
        .fixedSize()
        .accessibilityLabel("File kinds")
        .disabled(duplicates.isScanning)
    }

    private func chooseFolder() {
        duplicates.app.pickFolders(for: NSApp.keyWindow, prompt: "Choose") { urls in
            guard let url = urls.first else { return }
            let roots = duplicates.app.model.settings.roots
            guard roots.contains(where: { FolderSelection.isInside(url.path, $0.path) }) else {
                return log("duplicates: \(tildePath(url.path)) isn't in a folder Nookshaw searches")
            }
            duplicates.folder = url.path
        }
    }
}

enum DuplicatesKinds {
    static func title(_ kind: FileKind) -> String {
        switch kind {
        case .screenshot: "Screenshots"
        case .image: "Pictures"
        case .pdf: "PDFs"
        case .doc: "Documents"
        case .audio: "Audio"
        case .video: "Videos"
        case .code: "Code"
        }
    }
}

/// What the scan is doing, and why it waits when it does.
private struct DuplicatesProgressView: View {
    let duplicates: DuplicatesController

    var body: some View {
        let progress = duplicates.progress
        VStack(spacing: 10) {
            if let progress, progress.phase == .lookAlikes, progress.total > 0 {
                NookProgressBar(value: Double(min(progress.completed, progress.total)),
                                total: Double(progress.total), label: "Comparing look-alikes")
                    .frame(width: 320)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(Self.describe(progress, filesRead: duplicates.filesRead))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(progress?.phase == .waiting ? Theme.accentText : Theme.text)
            if progress?.phase == .waiting {
                Text("The scan goes on by itself when that changes.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(24)
    }

    static func describe(_ progress: DuplicateProgress?, filesRead: Int) -> String {
        guard let progress else { return "Starting…" }
        switch progress.phase {
        case .scope: return progress.total > 0 ? "Listing files… \(progress.total)" : "Listing files…"
        case .quickHash, .fullHash: return "Comparing files that share a size… \(filesRead) read"
        case .lookAlikes:
            return "Comparing pictures and documents… \(progress.completed) of \(progress.total)"
        case .waiting: return "Waiting: \(progress.waitingReason ?? "power")"
        case .finished: return "Finishing…"
        }
    }
}

private struct DuplicatesMessage: View {
    let icon: NookIcon
    let title: String
    let detail: String

    var body: some View {
        NookEmptyState(icon: icon, title: title, message: detail)
            .padding(Theme.space(6))
    }
}

/// The groups, each a card of its files.
private struct DuplicatesList: View {
    let duplicates: DuplicatesController
    let report: DuplicateReport

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(report.groups) { group in
                        DuplicateGroupView(duplicates: duplicates, group: group)
                    }
                }
                .padding(Theme.space(4))
            }
            .onChange(of: duplicates.focused) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }
}

private struct DuplicateGroupView: View {
    let duplicates: DuplicatesController
    let group: DuplicateGroup

    var body: some View {
        GroupCard {
            VStack(alignment: .leading, spacing: Theme.space(1)) {
                HStack(spacing: Theme.space(2)) {
                    DuplicateKindBadge(kind: group.kind)
                    Text(group.kind == .exact
                         ? "\(group.members.count) files · \(bytes(group.members.first?.size ?? 0)) each"
                         : "\(group.members.count) files")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .layoutPriority(1)
                    Spacer(minLength: Theme.space(2))
                    if group.members.allSatisfy({ duplicates.selected.contains($0.id) }) {
                        Label { Text("One copy must stay") } icon: { Image(nook: .info).nookIcon(size: 11) }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.danger)
                    } else if group.kind == .lookAlike {
                        Text("Not the same file: tick only what you don't need")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .padding(.bottom, Theme.space(1))
                ForEach(group.members) { member in
                    DuplicateMemberRow(duplicates: duplicates, member: member, keep: member.id == group.keepID)
                        .id(member.id)
                }
            }
            .padding(.vertical, Theme.space(3))
        }
    }
}

struct DuplicateKindBadge: View {
    let kind: DuplicateGroupKind

    var body: some View {
        NookTag(kind == .exact ? "Exact copies" : "Look-alikes", style: kind == .exact ? .accent2 : .accent)
    }
}

/// One file: its tick, thumbnail, name and folder, size and date, the keep suggestion, and Quick Look / Finder.
private struct DuplicateMemberRow: View {
    let duplicates: DuplicatesController
    let member: DuplicateMember
    let keep: Bool

    var body: some View {
        let url = URL(fileURLWithPath: member.path)
        let focused = duplicates.focused == member.id
        HStack(spacing: Theme.space(3)) {
            Toggle("", isOn: Binding(get: { duplicates.selected.contains(member.id) },
                                     set: { _ in duplicates.toggle(member.id) }))
                .toggleStyle(.nookCheckbox(showsLabel: false))
                .help("Move this file to the Trash")
                .accessibilityLabel("Move \(url.lastPathComponent) to the Trash")
            ThumbnailView(url: url, side: 48)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.space(2)) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if keep {
                        NookTag("Keep", style: .accent2)
                            .help("Suggested copy to keep: in a preferred folder, else the oldest, else the shortest path")
                    }
                }
                // The folder's name; the full path is on Show in Finder, which reveals it.
                LocationLabel(path: member.path, root: url.deletingLastPathComponent().path)
            }
            // Clicks, double-clicks, drags and right-clicks fall through to the row's FileDragArea.
            .allowsHitTesting(false)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(bytes(member.size))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(Self.date(member.mtime))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
            .monospacedDigit()
            .allowsHitTesting(false)
            NookIconButton(.eye, label: "Quick Look (Space)") { duplicates.quickLook(member) }
            NookIconButton(.folderSearch, label: "Show \(tildePath(member.path)) in Finder (⌘↩)") { duplicates.showInFinder(member) }
        }
        .padding(.horizontal, Theme.space(1.5))
        .padding(.vertical, Theme.space(2))
        .background(FileDragArea(url: url, onClick: { duplicates.focused = member.id },
                                 onOpen: { duplicates.open(member) }))
        .selectableRow(isSelected: focused, cornerRadius: Theme.Radius.md)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(url.lastPathComponent), \(bytes(member.size))\(keep ? ", suggested to keep" : "")")
    }
    private static func date(_ timestamp: TimeInterval) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        return Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// What's ticked, what it frees, and Move to Trash; then what the move did.
private struct DuplicatesFooter: View {
    let duplicates: DuplicatesController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let result = duplicates.trashResult {
                outcome(result)
            }
            if let report = duplicates.report, !report.groups.isEmpty {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        summary(report).font(.system(size: 14))
                        if let note = leftOut(report) {
                            Text(note).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    if duplicates.moving {
                        ProgressView().controlSize(.small)
                    }
                    Button { duplicates.confirmMoveToTrash() } label: {
                        Label { Text("Move \(duplicates.selected.count) to Trash…") } icon: {
                            Image(nook: .trash2).nookIcon()
                        }
                    }
                    .buttonStyle(.nook(.destructive))
                    .disabled(!duplicates.canMoveToTrash)
                }
            }
        }
    }

    private func summary(_ report: DuplicateReport) -> Text {
        let exact = report.groups.filter { $0.kind == .exact }.count
        let alike = report.groups.count - exact
        let parts = DuplicateSummary.text(ticked: duplicates.selected.count, bytes: duplicates.selectedBytes,
                                          exactGroups: exact, lookAlikeGroups: alike)
            .components(separatedBy: " · ")
        let sets = parts.dropFirst(2).map { " · " + $0 }.joined()
        return Text(parts.prefix(2).joined(separator: " · ")).fontWeight(.semibold).foregroundColor(Theme.text)
            + Text(sets).foregroundColor(Theme.textSecondary)
    }

    /// The files the scan couldn't compare, so the counts don't look like everything was checked.
    private func leftOut(_ report: DuplicateReport) -> String? {
        let skipped = report.skipped
        let parts = [(skipped.stale, "changed since indexing"), (skipped.cloudOnly, "only in the cloud"),
                     (skipped.unreadable, "unreadable"), (skipped.withoutVector, "not indexed yet"),
                     (skipped.multipleVectors, "too long to compare by meaning")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        var note = parts.isEmpty ? nil : "Left out: " + parts.joined(separator: ", ") + "."
        if report.comparisonsTruncated {
            note = (note.map { $0 + " " } ?? "") + "Some very similar pictures were only partly compared."
        }
        return note
    }

    @ViewBuilder private func outcome(_ result: DuplicateTrashResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text("Moved \(result.moved.count) \(result.moved.count == 1 ? "file" : "files") "
                     + "(\(bytes(result.bytesFreed))) to the Trash")
            } icon: {
                Image(nook: .trash2).nookIcon(size: 12)
            }
                .font(.system(size: 12, weight: .medium))
            ForEach(Array(result.skipped.prefix(5).enumerated()), id: \.offset) { _, skip in
                Text("Kept \(URL(fileURLWithPath: skip.member.path).lastPathComponent): \(skip.reason)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if result.skipped.count > 5 {
                Text("and \(result.skipped.count - 5) more kept").font(.system(size: 11)).foregroundStyle(Theme.danger)
            }
        }
    }
}

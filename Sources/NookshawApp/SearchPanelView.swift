import AppKit
import NookshawKit
import SwiftUI

struct SearchPanelView: View {
    @Bindable var controller: SearchPanelController

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding([.horizontal, .top], 14)
            if controller.phase == .empty {
                examples
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
            } else {
                content
                    .frame(maxHeight: .infinity)
                footer
            }
        }
        .frame(width: SearchPanelController.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .nookWindow(.panel)
    }

    /// The pill field: what to type, the tag filters, and what the engine is busy with.
    private var header: some View {
        HStack(spacing: 14) {
            // A search of code shows it: the field's magnifier becomes code's mark.
            Image(nook: controller.isCode ? .code : .search)
                .nookIcon(size: controller.isCode ? 19 : 22)
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
                .help(controller.isCode ? "Searching your code" : "")
                .accessibilityHidden(true)
            SearchField(text: $controller.query, fontSize: 20, placeholder: SearchPanelController.placeholder) {
                controller.field = $0
            }
            // Tag filters (on-demand AI): each `tag:` of the query as a chip whose × takes it out.
            ForEach(TagChip.tags(in: controller.query), id: \.self) { tag in
                TagChip(tag: tag) { controller.query = TagQuery.removing(tag, from: controller.query) }
            }
            if controller.phase == .words, controller.encoder == .starting {
                ProgressView().controlSize(.small)
            }
            if let activity = controller.model.activityBadge {
                NookTag(activity)
                    .help(controller.model.statusLine)
            }
            if !controller.query.isEmpty {
                Button { controller.query = "" } label: {
                    Image(nook: .circleX).nookIcon(size: 18, weight: .medium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .help("Clear")
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: SearchPanelController.fieldHeight)
        .background(Pill().fill(Theme.surfaceRaised))
    }

    /// Nothing typed: three queries that teach "describe it" (and `code:`, with code search on); a click runs one.
    private var examples: some View {
        HStack(spacing: 8) {
            Text("Try")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            ForEach(controller.examples, id: \.self) { example in
                PillToggleChip(example) { controller.tryExample(example) }
                    .help("Search for “\(example)”")
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var content: some View {
        if controller.phase == .codeHint || controller.phase == .codeOff {
            CodeHint(controller: controller)
                .padding(14)
        } else if controller.results.isEmpty {
            Group {
                if controller.phase == .words {
                    Text("Searching…")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !controller.model.hasFolders {
                    NookEmptyState(icon: .folder, title: "No folders chosen yet",
                                   message: "Nookshaw only searches the folders you pick.",
                                   actionTitle: "Choose Folders…") { controller.chooseFolders() }
                } else if controller.isCode {
                    NookEmptyState(icon: .code, title: "No good matches in your code",
                                   message: "Try saying what the code does, or a name that's in it.")
                } else {
                    NookEmptyState(icon: .search, title: "No good matches",
                                   message: "Try what you'd see or hear in it, or words you remember from it.")
                }
            }
            .padding(14)
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            HStack(spacing: 0) {
                ResultList(controller: controller)
                    .frame(width: SearchPanelController.listWidth)
                Group {
                    if let row = controller.selectedRow {
                        VStack(alignment: .leading, spacing: 14) {
                            PreviewPane(row: row, imageSize: CGSize(width: 420, height: 170),
                                        open: { controller.openSelected() })
                            PreviewActions(row: row, open: { controller.openSelected() },
                                           reveal: { controller.revealSelected() })
                        }
                    } else if controller.selection == SearchPanelController.weakerToggle {
                        WeakerExplainer(count: controller.results.weaker.count, expanded: controller.showWeaker)
                    }
                }
                .padding(.top, 18)
                .padding(.leading, 8)
                .padding(.trailing, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private var footer: some View {
        KeyHintFooter(hints) {
            Text(statusText)
        }
    }

    /// The keys, saying where ↩ and Space go for a page or moment ("Open at 0:06", "Quick Look at 0:06"), and for
    /// code, at which line ("Open in Zed at line 12").
    private var hints: [KeyHint] {
        let row = controller.selectedRow
        let open: String, look: String
        if let row, row.kind == .code {
            open = row.openTitle + (row.segment == .lines ? " at line \(row.codeLine)" : "")
            look = "Quick Look"
        } else {
            open = row?.openTitle ?? "Open"
            look = "Quick Look" + (row?.jump.map { " at \($0)" } ?? "")
        }
        return [KeyHint(["↩"], open), KeyHint(["⌘↩"], "Reveal"), KeyHint(["Space"], look),
                KeyHint(["⌘C"], "Copy")]
    }

    private var statusText: String {
        if let note = controller.note { return note }
        switch controller.phase {
        case .words:
            return controller.encoder == .starting ? "Matching words; meaning search is warming up…" : "Matching words…"
        case .wordsOnly:
            return controller.model.meaningUnavailable ?? "Words only: meaning search isn't available"
        case .codeHint, .codeOff:
            return controller.phase == .codeOff ? "Code search is off" : "Searching your code"
        case .meaning, .empty:
            if controller.isCode, let indexing = controller.model.status.code.indexing, indexing.total > 0 {
                return "Still reading code (\(Int(Double(indexing.done) / Double(indexing.total) * 100))%): some isn't in yet"
            }
            if !controller.isCode, let caveat = controller.model.resultsCaveat { return caveat }
            let count = controller.results.strongRows.count
            let weaker = controller.results.weaker.count
            return (count == 1 ? "1 result" : "\(count) results") + (controller.isCode ? " in your code" : "")
                + (weaker > 0 ? " · \(weaker) weaker" : "")
        }
    }
}

private struct ResultList: View {
    let controller: SearchPanelController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(controller.results.groups) { group in
                        GroupHeader(title: group.kind.title)
                        ForEach(group.rows) { row in
                            ResultRowView(row: row, selected: row.id == controller.selection)
                                .id(row.id)
                                .overlay(FileDragArea(url: row.url, openTitle: row.openTitle,
                                                      onClick: { controller.select(row) },
                                                      onOpen: {
                                                          controller.select(row)
                                                          controller.openSelected()
                                                      }))
                        }
                        if group.total > group.rows.count {
                            Button {
                                controller.openInWindow(group.kind)
                            } label: {
                                Text("Show all \(group.total) \(group.kind.title.lowercased())…")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.accentText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                            .help("Open them in the Nookshaw window (⌘O shows everything)")
                        }
                    }
                    if !controller.results.weaker.isEmpty {
                        WeakerRow(count: controller.results.weaker.count, expanded: controller.showWeaker,
                                  selected: controller.selection == SearchPanelController.weakerToggle)
                            .id(SearchPanelController.weakerToggle)
                            .onTapGesture { controller.toggleWeaker() }
                            .padding(.top, 6)
                        if controller.showWeaker {
                            ForEach(controller.results.weaker) { row in
                                ResultRowView(row: row, selected: row.id == controller.selection)
                                    .id(row.id)
                                    .opacity(0.85)
                                    .overlay(FileDragArea(url: row.url, openTitle: row.openTitle,
                                                          onClick: { controller.select(row) },
                                                          onOpen: {
                                                              controller.select(row)
                                                              controller.openSelected()
                                                          }))
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .onChange(of: controller.selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }
}

struct GroupHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// "▸ 14 weaker matches", selectable with the arrows like a result; ↩ or a click unfolds them.
private struct WeakerRow: View {
    let count: Int
    let expanded: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(nook: .chevronRight)
                .nookIcon(size: 11, weight: .bold)
                .rotationEffect(.degrees(expanded ? 90 : 0))
            Text(expanded ? "Weaker matches" : "\(count) weaker \(count == 1 ? "match" : "matches")")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .selectableRow(isSelected: selected)
        .accessibilityAddTraits(.isButton)
    }
}

private struct WeakerExplainer: View {
    let count: Int
    let expanded: Bool

    var body: some View {
        NookEmptyState(icon: .layers,
                       title: expanded ? "Weaker matches" : "\(count) weaker \(count == 1 ? "match" : "matches")",
                       message: "They match much less well than the results above. Press Return to "
                           + (expanded ? "fold them away." : "show them."))
    }
}

/// A file's picture: Quick Look's thumbnail, else its icon. Given the result it's for, a document shows its text tile
/// instead (D13): its type and first lines, never a blank page.
struct ThumbnailView: View {
    static let side: CGFloat = 36
    let url: URL
    var side: CGFloat = ThumbnailView.side
    var width: CGFloat?
    /// The file type's icon, not a picture of the file.
    var iconOnly = false
    /// The result shown, for its text tile.
    var row: ResultRow?
    @State private var image: NSImage?
    @State private var loaded = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let row, !iconOnly, row.kind.showsTextTile || loaded && image == nil && row.kind == .pdf {
                ResultTextTile(row: row, size: CGSize(width: width ?? side, height: side))
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(2)
            }
        }
        .frame(width: width ?? side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 60 ? Theme.Radius.sm : 6, style: .continuous))
        .task(id: url) {
            loaded = false
            guard !iconOnly, row?.kind.showsTextTile != true else { return }
            image = Thumbnails.shared.cached(url, side: side)
            if image == nil {
                image = await Thumbnails.shared.load(url, side: side, scale: scale)
            }
            loaded = true
        }
    }
}

/// The search field. AppKit, so the panel and the window can focus it and see its text selection (for ⌘C) directly;
/// the arrows, ↩ and Esc never reach it, because their key monitors take those first.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 22
    let placeholder: String
    var onMake: (NSTextField) -> Void = { _ in }
    /// The field got the cursor (true) or lost it (false).
    var onFocus: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingField()
        field.onFocus = onFocus
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.placeholderAttributedString = attributedPlaceholder
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search")
        onMake(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        (field as? FocusReportingField)?.onFocus = onFocus
        // While an input method composes (Korean, Japanese, Chinese), the field is ahead of `text` until the syllable
        // is committed, and writing `text` back would cut the composition short ("사어ㅂ" typed for "사업").
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderAttributedString = attributedPlaceholder
    }

    private var attributedPlaceholder: NSAttributedString {
        NSAttributedString(string: placeholder, attributes: [.foregroundColor: Theme.NS.textSecondary,
                                                             .font: NSFont.systemFont(ofSize: fontSize)])
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// A text field that says when it gets the cursor and when it gives it up (its editing ends).
final class FocusReportingField: NSTextField {
    var onFocus: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(true) }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus(false)
    }
}

/// "code:" typed: what to type after it, or (without code folders) how to turn code search on.
private struct CodeHint: View {
    let controller: SearchPanelController

    static let examples = ["code: retry a request with backoff", "code: where the settings are saved",
                           "code: parse the command line options"]

    var body: some View {
        Group {
            if controller.phase == .codeOff {
                NookEmptyState(icon: .code, title: "Code search is off",
                               message: "Nookshaw can find code by what it does, in the folders you pick. Code gets "
                                   + "an index of its own and never shows up in other searches.",
                               actionTitle: "Choose Code Folders…") { controller.setUpCodeSearch() }
            } else {
                NookEmptyState(icon: .code, title: "Search your code",
                               message: "Say what the code does, or type a name that's in it.") {
                    ForEach(Self.examples, id: \.self) { example in
                        PillToggleChip(example) { controller.tryExample(example) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

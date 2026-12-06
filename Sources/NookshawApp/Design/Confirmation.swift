import AppKit
import NookshawKit
import SwiftUI

/// What a confirmation says and offers (D9): one shape for every moment that deletes, sends something off the Mac,
/// heats it or needs an answer. Build one in a static factory beside the code that asks, so debug hooks can draw it.
struct ConfirmationSpec {
    enum Kind: String, CaseIterable {
        /// Deletes, trashes or clears: trash glyph on the shared accent disc, and the only terracotta primary.
        case destructive
        /// Sends something off the Mac.
        case cloud
        /// Costly or risky but not destructive (the Mac is warm, access is missing).
        case warning
        /// Needs an answer and nothing more.
        case info
    }

    enum Choice {
        case primary, secondary
    }

    var kind: Kind
    var title: String
    /// Nil when the title says it all ("Put 3 names back?").
    var body: String?
    /// Files the action touches, as names; shown as chips under the body, scrolling past about six rows.
    var files: [String] = []
    /// A checkbox above the buttons ("Also remove pinned items"); its state comes back with the answer.
    var checkbox: String?
    var checked = false
    var primary: String
    /// Nil for a lone acknowledgement ("OK"); Escape still answers it unconfirmed.
    var secondary: String? = "Cancel"
    /// What Return presses. Keep the default the old `NSAlert` had (Move to Trash's is Cancel). With no secondary,
    /// Return presses the primary whatever this says.
    var defaultChoice: Choice = .primary
    /// The icon in the circle; nil takes the kind's.
    var icon: NookIcon?

    var resolvedIcon: NookIcon {
        if let icon { return icon }
        switch kind {
        case .destructive: return .trash2
        case .cloud: return .cloudUpload
        case .warning: return .triangleAlert
        case .info: return .info
        }
    }

    /// What Return actually presses: the primary when there is no secondary to default to.
    var resolvedDefault: Choice { secondary == nil ? .primary : defaultChoice }

    /// What VoiceOver says for the kind, on the icon circle.
    var spokenKind: String {
        switch kind {
        case .destructive: "Deletes"
        case .cloud: "Leaves this Mac"
        case .warning: "Warning"
        case .info: "Information"
        }
    }
}

/// Shows a `ConfirmationSpec`: as a sheet on the window that asked, or centered and modal when none did.
enum Confirm {
    /// Whether the primary was chosen, and the checkbox's state either way.
    typealias Answer = (confirmed: Bool, checked: Bool)

    /// With no window the confirmation runs modally (`run`), so `completion` has run by the time this returns; on a
    /// window it runs when the sheet ends. Either way it runs exactly once: closing the window under the sheet answers
    /// unconfirmed and takes the sheet down with it.
    static func ask(_ spec: ConfirmationSpec, in window: NSWindow?, completion: @escaping (Answer) -> Void) {
        guard let window else { return completion(run(spec)) }
        SheetSession(panel: makePanel(spec), parent: window, fallback: (false, spec.checked), completion: completion)
            .begin()
    }

    /// Runs the confirmation modally, centered, and returns the answer: for callers that waited on `NSAlert.runModal()`.
    @discardableResult
    static func run(_ spec: ConfirmationSpec) -> Answer {
        let panel = makePanel(spec)
        panel.onAnswer = { _ in NSApp.stopModal() }
        panel.center()
        bringAppToFront()
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return panel.answer ?? (false, spec.checked)
    }

    /// The confirmation's panel, not yet shown: for `ask`, and for debug hooks that draw it.
    static func makePanel(_ spec: ConfirmationSpec) -> ConfirmationPanel {
        let panel = ConfirmationPanel(spec: spec)
        panel.layoutIfNeeded()
        return panel
    }
}

/// One confirmation shown as a sheet, from `begin` until it has answered. It holds the panel while it is up (AppKit's
/// sheet handler and the close observer both keep the session), and answers unconfirmed if the parent window closes
/// first: AppKit never calls the sheet handler then, and would leave the sheet attached to the closed window.
private final class SheetSession {
    let panel: ConfirmationPanel
    weak var parent: NSWindow?
    let fallback: Confirm.Answer
    let completion: (Confirm.Answer) -> Void
    private var closeObserver: NSObjectProtocol?
    private var finished = false

    init(panel: ConfirmationPanel, parent: NSWindow, fallback: Confirm.Answer,
         completion: @escaping (Confirm.Answer) -> Void) {
        self.panel = panel
        self.parent = parent
        self.fallback = fallback
        self.completion = completion
    }

    func begin() {
        guard let parent else { return finish() }
        panel.onAnswer = { [weak self] _ in self?.endSheet() }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent,
                                                               queue: .main) { [self] _ in
            MainActor.assumeIsolated { parentWillClose() }
        }
        parent.beginSheet(panel) { [self] _ in finish() }
    }

    private func parentWillClose() {
        panel.respond(false)   // ends the sheet through `onAnswer` while the parent is still up
        finish()               // in case AppKit didn't call the handler for a closing parent
    }

    private func endSheet() {
        if let parent, parent.attachedSheet === panel { parent.endSheet(panel) } else { finish() }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        panel.onAnswer = { _ in }
        panel.orderOut(nil)
        completion(panel.answer ?? fallback)
    }
}

/// The panel a confirmation lives in: titled (so it can take the keyboard and present as a sheet) with the titlebar
/// hidden under the content. Escape answers unconfirmed even when Cancel is the default button or there is none.
final class ConfirmationPanel: NSPanel {
    private(set) var answer: Confirm.Answer?
    var onAnswer: (Confirm.Answer) -> Void = { _ in }
    private let state: ConfirmationState

    init(spec: ConfirmationSpec) {
        state = ConfirmationState(checked: spec.checked)
        super.init(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        applyNookTitledChrome()
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        title = spec.title
        setAccessibilitySubrole(.dialog)
        let view = ConfirmationView(spec: spec, state: state) { [weak self] confirmed in self?.respond(confirmed) }
        let hosting = NSHostingView(rootView: view.nookWindow())
        hosting.safeAreaRegions = []   // the hidden titlebar adds no inset; the view pads itself
        hosting.frame.size = hosting.fittingSize
        contentView = hosting
        setContentSize(hosting.fittingSize)
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { respond(false) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return respond(false) }   // Esc, when nothing in the view took it
        super.keyDown(with: event)
    }

    /// Answers once; later answers (a second click, the parent closing after Cancel) are ignored.
    func respond(_ confirmed: Bool) {
        guard answer == nil else { return }
        let answer = (confirmed: confirmed, checked: state.checked)
        self.answer = answer
        onAnswer(answer)
    }
}

final class ConfirmationState: ObservableObject {
    @Published var checked: Bool

    init(checked: Bool) {
        self.checked = checked
    }
}

/// The confirmation's content (`28 · 34 · 40 · 41` in the mock): the kind's icon circle, a display-font title, the
/// body, file chips, the checkbox, then the secondary as a ghost and the primary filled. When Cancel is the default it
/// is outlined and ringed instead, so the button Return presses is the one that looks it.
struct ConfirmationView: View {
    let spec: ConfirmationSpec
    @ObservedObject var state: ConfirmationState
    var answer: (Bool) -> Void = { _ in }

    static let width: CGFloat = 360
    /// About six rows of file chips; longer lists scroll.
    static let filesMaxHeight: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(nook: spec.resolvedIcon)
                .nookIcon(size: 22)
                .foregroundStyle(circle.icon)
                .frame(width: 48, height: 48)
                .background(Circle().fill(circle.fill))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spec.spokenKind)
            Text(spec.title)
                .font(.nookDisplay(22))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let body = spec.body {
                Text(body)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(Theme.text.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !spec.files.isEmpty {
                UpToHeight(max: Self.filesMaxHeight) {
                    ScrollView(.vertical) {
                        ChipFlow(spacing: 6) {
                            ForEach(spec.files.indices, id: \.self) { NookTag(spec.files[$0], icon: .fileText) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.automatic)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Files: " + spec.files.joined(separator: ", "))
            }
            if let checkbox = spec.checkbox {
                Toggle(checkbox, isOn: $state.checked)
                    .toggleStyle(.nookCheckbox)
                    .font(.system(size: 14))
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let secondary = spec.secondary {
                    choice(secondary, .secondary) { answer(false) }
                }
                choice(spec.primary, .primary) { answer(true) }
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: Self.width, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(spec.title)
    }

    @ViewBuilder
    private func choice(_ title: String, _ which: ConfirmationSpec.Choice, action: @escaping () -> Void) -> some View {
        let isDefault = spec.resolvedDefault == which
        let ringed = isDefault && which == .secondary
        let button = Button(title, action: action)
            .buttonStyle(.nook(style(which, isDefault: isDefault)))
            // The default cue for a default Cancel (a primary's fill is its own): the kit's ring, as NSAlert pulsed it.
            .overlay(DefaultRing().opacity(ringed ? 1 : 0))
        // Return presses the default; Escape is Cancel's unless Cancel is the default (the panel catches it then).
        if isDefault {
            button.keyboardShortcut(.defaultAction)
        } else if which == .secondary {
            button.keyboardShortcut(.cancelAction)
        } else {
            button
        }
    }

    private func style(_ which: ConfirmationSpec.Choice, isDefault: Bool) -> NookButtonStyle.Kind {
        switch which {
        case .primary: spec.kind == .destructive ? .destructive : .ink
        case .secondary: isDefault ? .secondary : .ghost
        }
    }

    private var circle: (fill: Color, icon: Color) {
        switch spec.kind {
        case .destructive: (Self.dangerFill, Self.dangerIcon)
        case .cloud, .warning: (Self.dangerFill, Self.dangerIcon)
        case .info: (Theme.surfaceRaised, Theme.textSecondary)
        }
    }

    // Destructive, cloud and warning share the mock’s accent-200/800 disc; the glyph conveys the kind.
    private static let dangerFill = pair(Palette.terracotta[200], Palette.terracotta[400].opacity(0.28), "confirmDangerFill")
    private static let dangerIcon = pair(Palette.terracotta[800], Palette.terracotta[200], "confirmDangerIcon")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}

/// The ring around a default Cancel: the kit's 2-point focus ring, outside the button.
private struct DefaultRing: View {
    var body: some View {
        Pill().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).allowsHitTesting(false)
    }
}

/// Its one subview at its ideal height up to `max`, and at `max` past it: wrap a `ScrollView` so it hugs short content.
private struct UpToHeight: Layout {
    var max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Lays chips out in rows, wrapping at the proposed width.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1] = (last.indices + [index], last.width + spacing + size.width,
                                        max(last.height, size.height))
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}

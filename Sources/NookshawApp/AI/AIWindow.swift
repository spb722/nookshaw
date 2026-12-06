import AppKit
import NookshawKit
import Observation
import SwiftUI

/// A plain window for an AI action (Ask, a file's summary or check, rename review, the batch), built when first shown
/// and freed when closed, as the search window is. The Dock icon shows while one is open (`featureWindowsOpen`).
class AIWindowController: NSObject, NSWindowDelegate {
    unowned let app: AppController
    unowned let ai: AIController
    private(set) var window: NSWindow?
    private let title: String
    private let size: NSSize
    private let limits = AIWindowLimits()
    private var lastIdealHeight: CGFloat = 0
    private var hasPresented = false

    init(app: AppController, ai: AIController, title: String, size: NSSize) {
        self.app = app
        self.ai = ai
        self.title = title
        self.size = size
    }

    var isVisible: Bool { window?.isVisible == true }

    /// The window's content; called each time the window is built.
    func makeContent() -> AnyView { AnyView(EmptyView()) }

    /// Called as the window closes: stop what's running.
    func closing() {}

    func showWindow() {
        let window = self.window ?? makeWindow()
        guard !hasPresented else { return app.present(window) }
        // Let the scroll measure and lay out before ordering in, so the first visible frame is already fitted.
        window.contentView?.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.contentView?.layoutSubtreeIfNeeded()
                self.fitContent(height: self.lastIdealHeight)
                self.hasPresented = true
                self.app.present(window)
            }
        }
    }

    func close() {
        window?.close()
    }

    func setTitle(_ title: String) {
        window?.title = title
    }

    func snapshot(to url: URL) throws {
        if UserDefaults.standard.bool(forKey: "debugAIResizeCheck") { debugResizeCheck(to: url) }
        try Snapshot.write(window, to: url)
    }

    /// -debugAIResizeCheck YES: exercise both resize directions after showing, and capture the short scroll viewport.
    private func debugResizeCheck(to url: URL) {
        guard let window, let content = window.contentView else { return }
        log("debug ai resize: min \(window.minSize), max \(window.maxSize), initial \(window.frame.size)")
        let original = window.frame
        for height: CGFloat in [700, 350] {
            var frame = window.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            window.setFrame(frame, display: true)
            content.layoutSubtreeIfNeeded()
            fitContent(height: lastIdealHeight)
            log("debug ai resize: requested \(height), actual \(window.frame.height), "
                + "pass \(abs(window.frame.height - height) < 1)")
        }
        func checkScroll(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                log("debug ai scroll: document \(document.bounds.height), viewport \(scroll.contentView.bounds.height)")
                document.scroll(NSPoint(x: 0, y: document.bounds.maxY))
                log("debug ai scroll: offset after scroll \(scroll.contentView.bounds.origin.y)")
            }
            view.subviews.forEach(checkScroll)
        }
        checkScroll(content)
        try? Snapshot.write(window, to: url.deletingPathExtension().appendingPathExtension("short.png"))
        window.setFrame(original, display: true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 420, height: 200)
        // The title stays for the Window menu and Mission Control; the content draws its own heading.
        window.applyNookTitledChrome()
        let hostingView = NSHostingView(rootView: AIWindowRoot(content: makeContent(), limits: limits) { [weak self] height in
            DispatchQueue.main.async { self?.fitContent(height: height) }
        })
        // The controller fits content; SwiftUI must not turn ideal height into a min=max window constraint.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.center()
        self.window = window
        updateScreenLimit()
        return window
    }

    /// Fit once, then only grow for new content. A user's taller or shorter frame survives ordinary layouts.
    private func fitContent(height: CGFloat) {
        let previous = lastIdealHeight
        lastIdealHeight = height
        guard let window, let content = window.contentView, !window.inLiveResize, height > 0,
              !hasPresented || height > previous + 1 else { return }
        let maximum = limits.maximumHeight
        let ideal = min(max(200, height + content.safeAreaInsets.top + content.safeAreaInsets.bottom), maximum)
        let target = hasPresented ? max(window.frame.height, ideal) : ideal
        guard abs(window.frame.height - target) > 1 else { return }
        var frame = window.frame
        frame.origin.y = frame.maxY - target
        frame.size.height = target
        window.setFrame(frame, display: true)
    }

    private func updateScreenLimit() {
        guard let window else { return }
        limits.maximumHeight = min(760, (window.screen?.visibleFrame.height ?? 900) - 80)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateScreenLimit()
    }

    func windowWillClose(_ notification: Notification) {
        closing()
        window?.contentView = nil
        window = nil
        hasPresented = false
        lastIdealHeight = 0
        app.windowClosed()
    }

    /// Opens a file at a place (a citation, a quote's page): the PDF page, the moment, the line, as results open.
    func open(_ hit: SearchHit, words: String) {
        app.engine.open(ResultRow(hit, terms: Searcher.terms(words)))
    }
}

/// The band at the foot of every AI window: where it ran (`WhereItRan`), "Stopped", a note, then the window's actions.
struct AIFooter<Actions: View>: View {
    /// The provider label an answer carries (`AIController.providerLabel`), nil before anything ran.
    let provider: String?
    var stopped = false
    var note: String?
    let actions: Actions

    init(provider: String?, stopped: Bool = false, note: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.provider = provider
        self.stopped = stopped
        self.note = note
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            if let provider { WhereItRan(providerLabel: provider) }
            if stopped { NookTag("Stopped", style: .accent, icon: .pause) }
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .help(note)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(Theme.surface)
    }
}

extension AIFooter where Actions == EmptyView {
    init(provider: String?, stopped: Bool = false, note: String? = nil) {
        self.init(provider: provider, stopped: stopped, note: note) { EmptyView() }
    }
}

extension WhereItRan {
    /// From the label an answer carries: "Local · Qwen3 4B" is this Mac, "Cloud · Anthropic · <model>" that provider.
    init(providerLabel label: String) {
        var parts = label.components(separatedBy: " · ")
        let head = parts.removeFirst()
        if head == "Cloud", !parts.isEmpty {
            let provider = parts.removeFirst()
            self.init(.cloud(provider), model: parts.joined(separator: " · "))
        } else {
            self.init(.thisMac, model: head == "Local" ? parts.joined(separator: " · ") : label)
        }
    }
}

/// The 40-point sage tile with a file's kind, beside its name at the top of Summarize and Check.
struct AIFileTile: View {
    let kind: FileKind

    var body: some View {
        Image(nook: icon)
            .nookIcon(size: 20)
            .foregroundStyle(Theme.found)
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm + 4, style: .continuous)
                .fill(Theme.sageFill))
            .accessibilityHidden(true)
    }

    private var icon: NookIcon { Self.icon(for: kind) }

    static func icon(for kind: FileKind) -> NookIcon {
        switch kind {
        case .pdf, .doc: .fileText
        case .audio: .audioLines
        case .video: .film
        case .image, .screenshot: .image
        case .code: .code
        }
    }
}

/// A line that says what went wrong, in the danger color.
struct AIProblem: View {
    let text: String

    var body: some View {
        Label { Text(text) } icon: { Image(nook: .info).nookIcon(size: 13) }
            .font(.system(size: 13))
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Progress or a hint, with a sage sparkle: "Searching your files…".
struct AIStatus: View {
    let text: String
    var icon: NookIcon = .sparkles

    var body: some View {
        Label { Text(text) } icon: { Image(nook: icon).nookIcon(size: 13).foregroundStyle(Theme.accent) }
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Measure the scroll content itself: a ScrollView's ideal size can stay stale as a streamed answer grows.
struct AIContentScroll<Content: View>: View {
    let content: Content
    @State private var height: CGFloat?
    @Environment(\.aiScrollMaximum) private var maximum

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            content.background {
                GeometryReader { proxy in
                    Color.clear.preference(key: AIScrollHeight.self, value: proxy.size.height)
                }
            }
        }
        .frame(minHeight: 0, idealHeight: min(height ?? maximum, maximum), maxHeight: .infinity)
        .onPreferenceChange(AIScrollHeight.self) { height = $0 }
    }
}

/// Measures the ideal independently, while the actual layout follows the resizable window's proposal.
private struct AIWindowLayout: Layout {
    let measured: @Sendable (CGFloat) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        measured(subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height)
        subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

@Observable private final class AIWindowLimits {
    var maximumHeight: CGFloat = 760
}

private struct AIWindowRoot: View {
    let content: AnyView
    let limits: AIWindowLimits
    let measured: @Sendable (CGFloat) -> Void

    var body: some View {
        AIWindowLayout(measured: measured) { content }
            .environment(\.aiScrollMaximum, max(180, limits.maximumHeight - 180))
            .nookWindow()
    }
}

private struct AIScrollMaximum: EnvironmentKey {
    static let defaultValue: CGFloat = 560
}

private extension EnvironmentValues {
    var aiScrollMaximum: CGFloat {
        get { self[AIScrollMaximum.self] }
        set { self[AIScrollMaximum.self] = newValue }
    }
}

private struct AIScrollHeight: PreferenceKey {
    nonisolated static var defaultValue: CGFloat { 0 }
    nonisolated static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

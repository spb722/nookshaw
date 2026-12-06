import AppKit
import SwiftUI

/// -debugWindow kit        a scrolling gallery of every Design component and variant and each confirmation kind; logs
///                             any `NookIcon` whose SF Symbol doesn't resolve. Its snapshot draws the whole gallery,
///                             not only what the window shows. Its Look-alikes slider logs each edit
///                             ("kit: Look-alikes editing true/false"); -debugKitSlider YES then has VoiceOver's
///                             increment and decrement move it and logs the values ("kit: slider increment 0.9 → 0.91").
/// -debugConfirm destructive|cloud|warning|info   draw a sample confirmation of that kind (to -debugSnapshot), then,
///                             unless offscreen, show it as `Confirm.ask` would with no window (`:sheet` after the kind:
///                             as a sheet on the gallery window) and log the answer: "confirm: cancelled" or
///                             "confirm: confirmed checked=…". -debugKeys "esc" or "return" presses those keys on it
///                             ("close" closes the gallery under a sheet, which answers cancelled),
///                             -debugConfirmChecked YES ticks its checkbox first, -debugConfirmDefault secondary
///                             makes Cancel the default (as Move to Trash has it), -debugConfirmFiles <n> lists n
///                             sample files, -debugQuit YES quits after. Ignored (and logged) with -debugWindow.
extension DebugHooks {
    static let design = FeatureDebugHooks(
        drivesUI: ["debugConfirm"],
        windows: ["kit": { _, app in DebugKit.open(app) }],
        run: { app in
            let defaults = UserDefaults.standard
            guard let value = defaults.string(forKey: "debugConfirm") else { return }
            guard defaults.string(forKey: "debugWindow") == nil else {
                return log("confirm: -debugConfirm ignored with -debugWindow")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { DebugKit.confirm(value, app) }
        })
}

/// The gallery window and the sample confirmations.
@MainActor
enum DebugKit {
    private static var window: NSWindow?

    static func open(_ app: AppController) -> DebugWindowPage {
        checkIcons()
        let window = self.window ?? makeWindow()
        self.window = window
        app.present(window)
        if UserDefaults.standard.bool(forKey: "debugKitSlider") {
            // As an assistive app would: SwiftUI builds its accessibility tree only once one asks for it.
            for name in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
                NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: name))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { adjustSlider(in: window) }
        }
        return DebugWindowPage(loaded: { true }, draw: { url in
            try drawGallery(to: url)
            // On screen, the window server's picture too: the key window of the active app, as AppKit draws its
            // controls for real (offscreen, checkboxes and focus rings stay gray).
            if !AppController.offscreen {
                DebugHooks.save("kit on screen", { try Snapshot.capture(window, to: $0) },
                                to: DebugHooks.snapshotPath("onscreen"))
            }
        }, close: { window.close() })
    }

    /// `-debugConfirm <kind>[:sheet]`
    static func confirm(_ value: String, _ app: AppController) {
        let defaults = UserDefaults.standard
        let parts = value.split(separator: ":").map(String.init)
        let quit = { if defaults.bool(forKey: "debugQuit") { NSApp.terminate(nil) } }
        guard let kind = ConfirmationSpec.Kind(rawValue: parts[0]) else {
            log("confirm: no kind \"\(value)\" (destructive, cloud, warning or info)")
            return quit()
        }
        var spec = sample(kind)
        if defaults.bool(forKey: "debugConfirmChecked") { spec.checked = true }
        if defaults.string(forKey: "debugConfirmDefault") == "secondary" { spec.defaultChoice = .secondary }
        let files = defaults.integer(forKey: "debugConfirmFiles")
        if files > 0 { spec.files = (1...files).map { "Scan \($0).pdf" } }
        DebugHooks.save("confirmation \(kind)", { try Snapshot.write(Confirm.makePanel(spec), to: $0) },
                        to: DebugHooks.snapshotPath())
        guard !AppController.offscreen else { return quit() }
        var host: NSWindow?
        if parts.count > 1, parts[1] == "sheet" {
            let gallery = window ?? makeWindow()
            window = gallery
            app.present(gallery)
            host = gallery
        }
        let keys = defaults.string(forKey: "debugKeys")?.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        } ?? []
        // Scheduled before asking: with no window, `ask` doesn't return until the confirmation is answered, and the
        // main queue waits during a modal run, so these are timers in the common modes (the modal one included).
        for (index, key) in keys.enumerated() {
            let timer = Timer(timeInterval: 0.8 * Double(index + 1), repeats: false) { _ in MainActor.assumeIsolated {
                if key == "close" {
                    guard let host else { return log("keys: close needs :sheet") }
                    log("keys: close → \(Swift.type(of: host))")
                    return host.close()
                }
                guard let target = NSApp.modalWindow ?? host?.attachedSheet ?? NSApp.keyWindow,
                      let event = keyEvent(key, window: target.windowNumber)
                else { return log("keys: don't know \"\(key)\" or nothing to press it on") }
                log("keys: \(key) → \(Swift.type(of: target))")
                NSApp.postEvent(event, atStart: false)
            } }
            RunLoop.main.add(timer, forMode: .common)
        }
        log("confirm: showing \(kind)" + (host == nil ? "" : " as a sheet"))
        Confirm.ask(spec, in: host) { answer in
            log(answer.confirmed ? "confirm: confirmed checked=\(answer.checked)" : "confirm: cancelled")
            quit()
        }
    }

    /// The confirmations the mock shows (28, 40, 41) and one lone acknowledgement.
    static func sample(_ kind: ConfirmationSpec.Kind) -> ConfirmationSpec {
        switch kind {
        case .destructive:
            ConfirmationSpec(kind: .destructive, title: "Clear clipboard history?",
                             body: "Every item and its saved pictures are deleted from this Mac. Files that items "
                                + "point to are not touched.",
                             checkbox: "Also remove pinned items", primary: "Clear History")
        case .cloud:
            ConfirmationSpec(kind: .cloud, title: "Send to Anthropic?",
                             body: "This leaves your Mac. Text from these files goes to Claude Sonnet 4.5 in the "
                                + "cloud:",
                             files: ["lease.pdf", "Meeting notes.docx"], primary: "Send")
        case .warning:
            ConfirmationSpec(kind: .warning, title: "Your Mac is warm",
                             body: "Running the local model now makes it work harder and may spin up the fans. "
                                + "Continue anyway?",
                             primary: "Continue", secondary: "Not Now", icon: .thermometer)
        case .info:
            ConfirmationSpec(kind: .info, title: "Keyboard lock stopped",
                             body: "macOS turned the keyboard block off, so Nookshaw unlocked the keyboard.",
                             primary: "OK", secondary: nil, icon: .keyboard)
        }
    }

    /// Logs once whether every `NookIcon` has its SF Symbol on this macOS.
    private static func checkIcons() {
        let missing = NookIcon.allCases.filter { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: nil) == nil }
        if missing.isEmpty {
            log("kit: all \(NookIcon.allCases.count) icons resolve")
        } else {
            for icon in missing { log("kit: icon \(icon.rawValue) → \(icon.symbolName) doesn't resolve") }
        }
    }

    private static func makeWindow() -> NSWindow {
        let view = ScrollView { KitGallery().padding(.top, 20) }.nookWindow()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: KitGallery.width, height: 760),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Design Kit"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.applyNookTitledChrome(showsTitle: true)
        window.center()
        DispatchQueue.main.async { focusAppKitField(in: window) }
        return window
    }

    /// The whole gallery at its full height, in a window of its own (the scrolling one would cut it off). Never shown,
    /// so AppKit controls draw inactive (gray); the on-screen capture shows them in the `AccentColor`.
    private static func drawGallery(to url: URL) throws {
        let hosting = NSHostingView(rootView: KitGallery().nookWindow())
        let canvas = NSWindow(contentRect: NSRect(x: 0, y: 0, width: KitGallery.width, height: 760),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        canvas.isReleasedWhenClosed = false
        canvas.backgroundColor = Theme.NS.ground
        canvas.contentView = hosting
        // Measure only once SwiftUI has laid the gallery out in a window: before that, `fittingSize` came up short and
        // the capture lost its header and last row. Then size the window to it and lay out again.
        hosting.layoutSubtreeIfNeeded()
        canvas.setContentSize(NSSize(width: KitGallery.width, height: hosting.fittingSize.height))
        hosting.layoutSubtreeIfNeeded()
        focusAppKitField(in: canvas)
        try Snapshot.write(canvas, to: url)
    }

    /// `-debugKitSlider`: finds the Look-alikes slider the way VoiceOver does and increments then decrements it once.
    /// SwiftUI's elements answer the accessibility messages without adopting `NSAccessibilityProtocol`, so they're sent
    /// by selector.
    private static func adjustSlider(in window: NSWindow) {
        func get(_ node: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
        }
        func perform(_ node: NSObject, _ name: String) -> Bool {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return false }
            typealias Action = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(node.method(for: selector), to: Action.self)(node, selector)
        }
        func find(_ element: Any) -> NSObject? {
            guard let node = element as? NSObject else { return nil }
            if get(node, "accessibilityRole") as? String == NSAccessibility.Role.slider.rawValue,
               get(node, "accessibilityLabel") as? String == "Look-alikes" { return node }
            return (get(node, "accessibilityChildren") as? [Any] ?? []).lazy.compactMap(find).first
        }
        guard let slider = find(window) else {
            return log("kit: no Look-alikes slider in the accessibility tree")
        }
        func value() -> String { "\(get(slider, "accessibilityValue") ?? "nil")" }
        for action in ["increment", "decrement"] {
            let before = value()
            let done = perform(slider, "accessibilityPerform" + action.capitalized)
            log("kit: slider \(action) \(before) → \(value())" + (done ? "" : " (not performed)"))
        }
    }

    /// Gives the gallery's AppKit text field the keyboard, so its focus ring shows the accent.
    private static func focusAppKitField(in window: NSWindow) {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.identifier == KitAppKitField.identifier { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let content = window.contentView, let field = find(content) else {
            return log("kit: no AppKit field to focus")
        }
        window.makeFirstResponder(field)
    }

    private static func keyEvent(_ name: String, window: Int) -> NSEvent? {
        let table: [String: (UInt16, String)] = ["esc": (53, "\u{1B}"), "return": (36, "\r"), "tab": (48, "\t"),
                                                 "space": (49, " ")]
        guard let (code, characters) = table[name] else { return nil }
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
                                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                                keyCode: code)
    }
}

/// Every Design component in each of its variants, in light or dark as the app is.
private struct KitGallery: View {
    static let width: CGFloat = 960

    @State private var empty = ""
    @State private var filled = "payment error"
    @State private var images = true
    @State private var documents = false
    @State private var toggle = true
    @State private var selected = 1
    @State private var switchOn = true
    @State private var switchOff = false
    @State private var checkOn = true
    @State private var checkOff = false
    @State private var folder = "files"
    @State private var interval = 15
    @State private var similarity = 0.9
    @State private var volume = 40.0
    @State private var extensions = "heic, txt"
    @State private var noText = ""
    @State private var apiKey = "sk-example"

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            NookPanelHeader("Design Kit", subtitle: "Every component and variant, light and dark", icon: .layers) {
                NookTag("Wave 0", style: .accent)
            }
            appKit
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 28) {
                    buttons
                    fields
                    controls
                    tags
                    keycaps
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 28) {
                    rows
                    selection
                    places
                    notes
                    emptyStates
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            headersAndChrome
            confirmations
            icons
        }
        .padding(28)
        .frame(width: Self.width, alignment: .leading)
    }

    /// AppKit controls take the accent from the `AccentColor` asset rather than from `.tint`.
    private var appKit: some View {
        section("AppKit controls") {
            HStack(spacing: 20) {
                KitAppKitCheckbox(title: "On", isOn: true).fixedSize()
                KitAppKitCheckbox(title: "Off", isOn: false).fixedSize()
                KitAppKitCheckbox(title: "Disabled", isOn: true, isEnabled: false).fixedSize()
                Toggle("SwiftUI", isOn: $toggle).toggleStyle(.checkbox)
                KitAppKitField()
                    .frame(width: 320, height: 24)
            }
        }
    }

    private var buttons: some View {
        section("Buttons") {
            let kinds: [(String, NookButtonStyle.Kind)] = [("Primary", .primary), ("Secondary", .secondary),
                                                          ("Ghost", .ghost), ("Destructive", .destructive),
                                                          ("Ink", .ink)]
            ForEach(kinds, id: \.0) { title, kind in
                HStack(spacing: 8) {
                    Button(title) {}.buttonStyle(.nook(kind, size: .small))
                    Button(title) {}.buttonStyle(.nook(kind))
                    Button(title) {}.buttonStyle(.nook(kind, size: .large))
                    Button(title) {}.buttonStyle(.nook(kind)).disabled(true)
                }
            }
            HStack(spacing: 8) {
                NookIconButton(.copy, label: "Copy") {}
                NookIconButton(.pin, label: "Pin", kind: .secondary) {}
                NookIconButton(.trash2, label: "Delete", size: .small) {}
                NookIconButton(.settings, label: "Settings", size: .large, kind: .secondary) {}
                NookIconButton(.plus, label: "Add") {}.disabled(true)
                Text("small · regular · large · disabled")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var fields: some View {
        section("Fields") {
            PillField("Search files", text: $empty)
            PillField("Search files", text: $filled)
            PillField("Search everything", text: $empty, size: .large)
            PillField("Disabled", text: $filled).disabled(true)
            HStack(spacing: 8) {
                NookTextField("Extensions", text: $extensions, prompt: "e.g. heic, txt").frame(width: 150)
                NookTextField("Model", text: $noText, prompt: "claude-sonnet-5-5").frame(width: 150)
                NookTextField("API key", text: $apiKey, secure: true).frame(width: 110)
            }
            NookTextField("Disabled", text: $extensions).frame(width: 150).disabled(true)
            HStack(spacing: 6) {
                PillToggleChip("Images", icon: .image, isOn: $images)
                PillToggleChip("Documents", icon: .fileText, isOn: $documents)
                PillToggleChip("invoice from march") {}
                PillToggleChip("Off", isOn: .constant(false)).disabled(true)
            }
        }
    }

    /// Drawn in SwiftUI, so they keep their colors offscreen and in inactive windows, unlike the AppKit row above.
    private var controls: some View {
        section("Switches, checkboxes, selects") {
            HStack(spacing: 20) {
                Toggle("On", isOn: $switchOn).toggleStyle(.nookSwitch)
                Toggle("Off", isOn: $switchOff).toggleStyle(.nookSwitch)
                Toggle("Disabled", isOn: .constant(true)).toggleStyle(.nookSwitch).disabled(true)
                Toggle("Hidden label", isOn: $switchOn).toggleStyle(.nookSwitch(showsLabel: false))
            }
            HStack(spacing: 20) {
                Toggle("Also remove pinned items", isOn: $checkOn).toggleStyle(.nookCheckbox)
                Toggle("Off", isOn: $checkOff).toggleStyle(.nookCheckbox)
                Toggle("Disabled", isOn: .constant(true)).toggleStyle(.nookCheckbox).disabled(true)
            }
            HStack(spacing: 12) {
                NookSelect("Folder", selection: $folder, options: ["files", "Documents", "Desktop"], icon: .folder) { $0 }
                NookSelect("Remind me", selection: $interval, options: [5, 10, 15]) { "\($0) min before" }
                NookSelect("Disabled", selection: .constant("Off"), options: ["Off"]) { $0 }.disabled(true)
            }
            // Stacked, to fit the column: side by side they widened it and squeezed the other one.
            NookSlider("Look-alikes", value: $similarity, in: 0.8...1, step: 0.01, minimumLabel: "Similar",
                       maximumLabel: "Same", valueText: { $0.formatted(.percent.precision(.fractionLength(0))) },
                       onEditingChanged: { log("kit: Look-alikes editing \($0)") })
                .frame(width: 260)
            HStack(spacing: 20) {
                NookSlider("Volume", value: $volume, in: 0...100, step: 5).frame(width: 120)
                NookSlider("Disabled", value: .constant(0.3)).frame(width: 90).disabled(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach([0, 0.004, 0.53, 1], id: \.self) { value in
                    HStack(spacing: 10) {
                        NookProgressBar(value: value, label: "Indexing").frame(width: 200)
                        Text(value.formatted(.percent.precision(.fractionLength(0...1))))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                NookProgressBar(value: 215, total: 400, label: "Indexing", height: 6).frame(width: 200)
            }
        }
    }

    private var tags: some View {
        section("Tags") {
            HStack(spacing: 6) {
                NookTag("Accent", style: .accent)
                NookTag("On this Mac", style: .accent2, icon: .laptop)
                NookTag("Neutral", style: .neutral)
                NookTag("Outline", style: .outline)
            }
            HStack(spacing: 6) {
                NookTag("page 2", icon: .fileText)
                NookTag("finance", style: .accent, remove: {})
                NookTag("Exact copies", style: .neutral, icon: .copy)
                NookTag("on image", style: .onImage)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Theme.photoStandIn))
            }
        }
    }

    private var keycaps: some View {
        section("Keycaps") {
            HStack(spacing: 16) {
                Keycaps(caps: ["⇧", "⌘", "Space"])
                Keycaps(caps: ["⌘↩"])
                Keycaps(caps: ["⌘", "↩"], size: 14)
                Keycaps(caps: ["esc"])
                Keycaps(caps: ["␣"])
                Keycaps(caps: ["Space"], size: 10)
            }
            KeyHintFooter([(["↩"], "Open"), (["⌘", "↩"], "Reveal"), (["space"], "Quick Look")])
            KeyHintFooter([KeyHint(["↩"], "Paste"), KeyHint(["⌘", "C"], "Copy")], status: "12 items")
            KeyHintFooter([KeyHint(["↩"], "Open"), KeyHint(["␣"], "Quick Look")], status: "1 result") {
                Button("Clear") {}.buttonStyle(.nook(.ghost, size: .small))
            }
            KeyHintFooter([KeyHint(["esc"], "Close")]) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.on).frame(width: 7, height: 7)
                    Text("13 files indexed · up to date")
                }
            } trailing: {
                Text("1 result · 3 weaker")
            }
        }
    }

    private var rows: some View {
        section("Cards and rows") {
            GroupCard("Search", addTitle: "Add Folder…", add: {}, footnote: "Folders are searched as they change.") {
                SettingRow("Open at login", description: "Nookshaw starts with your Mac.") {
                    Toggle("Open at login", isOn: $toggle).toggleStyle(.nookSwitch(showsLabel: false))
                }
                SettingRow("Index on battery") {
                    Button("Change…") {}.buttonStyle(.nook(.secondary, size: .small))
                }
                CardRow {
                    HStack {
                        Label("Documents", systemImage: "folder").foregroundStyle(Theme.text)
                        Spacer()
                        Text("1,204 files").foregroundStyle(Theme.textSecondary)
                    }
                }
                SettingRow("No code folders yet.")
            }
        }
    }

    private var selection: some View {
        section("Selection rows") {
            VStack(spacing: 2) {
                ForEach(0..<3) { index in
                    HStack {
                        Image(nook: [NookIcon.image, .fileText, .film][index]).nookIcon().foregroundStyle(Theme.accent)
                        Text(["shot_payment_error.png", "Meeting notes.rtf", "standup.mov"][index])
                        Spacer()
                        Text(index == 1 ? "selected" : "").foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .selectableRow(isSelected: selected == index)
                    .onTapGesture { selected = index }
                }
            }
        }
    }

    private var places: some View {
        section("Where it ran · location · text tile") {
            HStack(spacing: 8) {
                WhereItRan(.thisMac, model: "Qwen3 4B")
                WhereItRan(.cloud("Anthropic"), model: "Claude Sonnet 4.5")
            }
            LocationLabel(path: NSHomeDirectory() + "/files/screenshots/shot_payment_error.png",
                          root: NSHomeDirectory() + "/files")
            LocationLabel(path: NSHomeDirectory() + "/Library/Application Support/Nookshaw/Index", reveal: true)
            HStack(spacing: 12) {
                TextTile(typeLabel: "rtf", text: "Design review moved to Thursday. Bring the payment error screenshots "
                    + "and the new onboarding copy.")
                    .frame(width: 150, height: 110)
                TextTile(typeLabel: "Note", text: "Lisbon flight confirmation\n\n  TP 1351 · seat 14C", icon: .stickyNote)
                    .frame(width: 110, height: 110)
            }
        }
    }

    private var notes: some View {
        section("Notes") {
            NookNote("Matches what's on screen", quote: Text("dashboard.payments.example.com — Invoices · ")
                + Text("Payment failed").bold() + Text(": Your card was declined"))
            NookNote("Matches its text", icon: .textSearch, quote: "\"Design review moved to Thursday at 3pm…\"")
            NookNote("Saved", icon: .circleCheck)
            HStack(spacing: 10) {
                Image(nook: .folder).nookIcon(size: 18).foregroundStyle(Theme.found)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sageFill))
                Text("Theme.sageFill: folder tiles, AI verdicts").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var headersAndChrome: some View {
        section("Headers and chrome") {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    NookPanelHeader("Clipboard", subtitle: "12 items · last copied 2 min ago", icon: .clipboard) {
                        NookIconButton(.settings, label: "Settings") {}
                    }
                    NookPanelHeader("Duplicates", titleSize: 22)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nookWindow()
                .overlay(Rectangle().strokeBorder(Theme.divider, lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 12) {
                    NookPanelHeader("Search", subtitle: ".panel chrome: rounded, on a clear window")
                    PillField("Search everything", text: $empty) {
                        Keycaps(caps: ["⌘", "K"], size: 10)
                    }
                }
                .padding(20)
                .nookWindow(.panel)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(Theme.photoStandIn.opacity(0.25))
            HStack(spacing: 8) {
                WhereItRan(.thisMac)
                LocationLabel(path: NSHomeDirectory() + "/files/lease.pdf", showsIcon: false)
            }
            HStack(spacing: 20) {
                ForEach(Array(zip(["sm", "md", "lg"], [Theme.Shadow.sm, .md, .lg])), id: \.0) { name, shadow in
                    Text(name)
                        .font(.system(size: 12))
                        .frame(width: 80, height: 44)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .fill(Theme.surfaceRaised))
                        .nookShadow(shadow)
                }
            }
            .padding(.bottom, 12)
        }
    }

    private var emptyStates: some View {
        section("Empty state") {
            NookEmptyState(icon: .inbox, title: "Nothing copied yet",
                           message: "Copy text, an image or a file and it shows up here.", actionTitle: "Open Settings") {}
            NookEmptyState(icon: .search, title: "No matches", message: "Try fewer words, or another kind.")
            NookEmptyState(title: "Nothing related yet") {
                Button("Add Folder…") {}.buttonStyle(.nook(.primary))
                Button("Learn More") {}.buttonStyle(.nook(.ghost))
            }
        }
    }

    private var confirmations: some View {
        section("Confirmations") {
            LazyVGrid(columns: [GridItem(.fixed(ConfirmationView.width), spacing: 28, alignment: .top),
                                GridItem(.fixed(ConfirmationView.width), alignment: .top)],
                      alignment: .leading, spacing: 28) {
                ForEach(ConfirmationSpec.Kind.allCases, id: \.self) { kind in
                    ConfirmationSample(spec: DebugKit.sample(kind))
                }
                ConfirmationSample(spec: Self.trashSample)
                ConfirmationSample(spec: Self.undoSample)
            }
            .padding(.bottom, 12)
        }
    }

    /// Move to Trash's: Cancel is the default and carries the ring; a long file list scrolls.
    private static let trashSample = ConfirmationSpec(
        kind: .destructive, title: "Move 14 files to Trash?",
        body: "You can put them back from the Trash.",
        files: (1...9).map { "IMG_04\($0)2 copy.jpg" } + ["Scan 2026-03-14 (1).pdf", "Scan 2026-03-14 (2).pdf",
                                                          "Quarterly report final final.docx", "lease (copy).pdf",
                                                          "Screenshot 2026-10-01 at 09.14.22.png"],
        primary: "Move to Trash", defaultChoice: .secondary)
    /// No body, a pre-ticked checkbox.
    private static let undoSample = ConfirmationSpec(kind: .info, title: "Put 3 names back?", checkbox: "Keep the log",
                                                     checked: true, primary: "Put Back")

    private var icons: some View {
        section("Icons") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 6), spacing: 10) {
                ForEach(NookIcon.allCases, id: \.self) { icon in
                    HStack(spacing: 6) {
                        Image(nook: icon).nookIcon(size: 15).foregroundStyle(Theme.accent).frame(width: 20)
                        Text(icon.rawValue).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.nookDisplay(20))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// A confirmation drawn in place, as the mock lays them side by side.
private struct ConfirmationSample: View {
    let spec: ConfirmationSpec
    @StateObject private var state: ConfirmationState

    init(spec: ConfirmationSpec) {
        self.spec = spec
        _state = StateObject(wrappedValue: ConfirmationState(checked: spec.checked))
    }

    var body: some View {
        ConfirmationView(spec: spec, state: state)
            // The shadow on the sheet's shape only, not on every label inside it.
            .background(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).fill(Theme.ground)
                .nookShadow(.lg))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.divider.opacity(0.5), lineWidth: 0.5))
    }
}

/// A real `NSButton` checkbox, to show the `AccentColor` asset on AppKit controls.
private struct KitAppKitCheckbox: NSViewRepresentable {
    let title: String
    let isOn: Bool
    var isEnabled = true

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = isOn ? .on : .off
        button.isEnabled = isEnabled
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {}
}

/// A real `NSTextField`; the gallery gives it the keyboard so its focus ring shows the accent.
private struct KitAppKitField: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("kit.appKitField")

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: "Focused AppKit field")
        field.identifier = Self.identifier
        field.setAccessibilityLabel("AppKit field")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}
}

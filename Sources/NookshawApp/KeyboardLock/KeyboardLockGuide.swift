import AppKit
import ApplicationServices
import SwiftUI

/// What macOS lets no app block, said in the guide, in Settings and in the README.
enum KeyboardLockLimits {
    static let items = [
        "The power button and Touch ID",
        "Password fields of other apps while they have secure input on",
        "Some system key combinations, such as Force Quit or Lock Screen on some macOS versions",
        "The hardware Fn/Globe key's own actions (emoji, dictation)",
    ]
}

/// Shown when a lock is started without Accessibility access: why it's needed, what can't be blocked, the button to
/// the right page of System Settings, and Try Again. No polling: the lock starts only when Try Again finds access.
final class KeyboardLockGuideController: NSObject, NSWindowDelegate {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    private unowned let lock: KeyboardLockController
    private let state = KeyboardLockGuideState()
    private var window: NSWindow?

    init(lock: KeyboardLockController) {
        self.lock = lock
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        state.problem = nil
        lock.app.present(window)
    }

    func close() {
        window?.close()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    private func makeWindow() -> NSWindow {
        state.openSettings = { [weak self] in self?.openSettings() }
        state.tryAgain = { [weak self] in self?.tryAgain() }
        state.cancel = { [weak self] in self?.close() }
        let host = NSHostingController(rootView: KeyboardLockGuideView(state: state))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.title = "Keyboard Lock"
        window.styleMask = [.titled, .closable]
        window.applyNookTitledChrome()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    private func openSettings() {
        // Asking once with the prompt also puts Nookshaw in the list, so the user only has to turn it on.
        let prompt = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        NSWorkspace.shared.open(Self.settingsURL)
    }

    private func tryAgain() {
        tryAgain(accessGranted: AXIsProcessTrusted())
    }

    private func tryAgain(accessGranted: Bool) {
        guard accessGranted else {
            state.problem = "Nookshaw doesn't have Accessibility access yet. Turn it on for Nookshaw in System Settings, "
                + "then press Try Again."
            return log("keyboard lock: Try Again, still no Accessibility access")
        }
        close()
        lock.startLock()
    }

    /// Exercise the guide's retry path without changing macOS permissions or making a real event tap.
    func debugTryAgain(accessGranted: Bool) {
        guard AppController.offscreen, lock.debugBlocker != nil else { return }
        tryAgain(accessGranted: accessGranted)
    }

    func debugExpandLimits() {
        guard AppController.offscreen else { return }
        state.showsLimits = true
    }

    func windowWillClose(_ notification: Notification) {
        lock.guideClosed()
    }
}

@Observable
final class KeyboardLockGuideState {
    var problem: String?
    var showsLimits = false
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var tryAgain: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}
}

struct KeyboardLockGuideView: View {
    @Bindable var state: KeyboardLockGuideState

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.space(4)) {
                Image(nook: .keyboard)
                    .nookIcon(size: 26)
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Theme.selection))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.space(2)) {
                    Text("Let Nookshaw hold the keyboard")
                        .font(.nookDisplay(28))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Text("macOS needs Accessibility access so keys don't reach your apps during a lock. "
                         + "Nookshaw never records what you type.")
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .foregroundStyle(Theme.text)
                }
                VStack(alignment: .leading, spacing: Theme.space(3)) {
                    step(1, "Open System Settings")
                    step(2, "Privacy & Security → Accessibility → turn on Nookshaw")
                    step(3, "Come back and press Try Again")
                }
                DisclosureGroup(isExpanded: $state.showsLimits) {
                    VStack(alignment: .leading, spacing: Theme.space(2)) {
                        ForEach(KeyboardLockLimits.items, id: \.self) { item in
                            HStack(alignment: .firstTextBaseline, spacing: Theme.space(1.5)) {
                                Text("•")
                                Text(item)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .padding(.top, Theme.space(2))
                } label: {
                    Text("What a lock can't block (power button, Touch ID…)")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Theme.textSecondary)
                if let problem = state.problem {
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.space(7))
            .padding(.top, Theme.space(10))
            .padding(.bottom, Theme.space(6))
            HStack(spacing: Theme.space(2)) {
                Button("Cancel", action: state.cancel)
                    .buttonStyle(.nook(.ghost))
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button("Try Again", action: state.tryAgain)
                    .buttonStyle(.nook(.secondary))
                    .keyboardShortcut(.defaultAction)
                Button("Open System Settings", action: state.openSettings)
                    .buttonStyle(.nook(.primary))
            }
            .padding(.horizontal, Theme.space(5))
            .padding(.vertical, Theme.space(4))
            .background(Theme.surface)
        }
        .font(.system(size: 13))
        .frame(width: 520)
        .nookWindow()
    }

    private func step(_ number: Int, _ instruction: String) -> some View {
        HStack(spacing: Theme.space(3)) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.accentFill))
            Text(instruction)
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number). \(instruction)")
    }
}

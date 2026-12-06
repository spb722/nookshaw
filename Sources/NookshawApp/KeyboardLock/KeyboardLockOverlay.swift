import AppKit
import NookshawKit
import Observation
import SwiftUI

/// What every display's overlay shows during a lock.
@Observable
final class KeyboardLockOverlayState {
    var remaining: TimeInterval = 0
    var escCount = 0
    var blackScreen = false
    var secureInputWarning = false
    @ObservationIgnored var unlock: () -> Void = {}
}

/// One display's overlay: borderless, above the menu bar and Dock (screen-saver level), on every Space and over
/// full-screen apps. It takes clicks, so the Unlock button works with the mouse.
final class KeyboardLockOverlayPanel: NSPanel {
    init(state: KeyboardLockOverlayState, screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = NSHostingView(rootView: KeyboardLockOverlayView(state: state))
    }

    // Borderless panels don't take the key status on their own; the button's first click needs it.
    override var canBecomeKey: Bool { true }

    func snapshot(to url: URL) throws {
        try Snapshot.write(self, to: url)
    }
}

struct KeyboardLockOverlayView: View {
    let state: KeyboardLockOverlayState

    private static let circle: CGFloat = 420

    var body: some View {
        ZStack {
            if state.blackScreen {
                Color.black
                VStack {
                    Spacer()
                    small
                        .padding(.bottom, Theme.space(6))
                }
            } else {
                Theme.surface
                Circle()
                    .fill(Theme.surfaceRaised)
                    .frame(width: Self.circle, height: Self.circle)
                    .accessibilityHidden(true)
                full
                // Below the circle, not in it: two more lines would push the content past its edges.
                if state.secureInputWarning {
                    let below = Self.circle / 2 + Theme.space(6)   // read here: the guide's closure is nonisolated
                    warning
                        .alignmentGuide(VerticalAlignment.center) { $0[.top] - below }
                }
            }
        }
        .nookWindow()
        .ignoresSafeArea()
    }

    private var full: some View {
        VStack(spacing: Theme.space(5)) {
            Image(nook: .keyboard)
                .nookIcon(size: 40)
                .foregroundStyle(Theme.swatch(Palette.neutral[100]))
                .frame(width: 88, height: 88)
                .background(Circle().fill(Theme.swatch(Palette.accent)))
                .accessibilityHidden(true)
            Text("Keyboard locked")
                .font(.nookDisplay(40))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Theme.space(2)) {
                Text("Press")
                Text("esc")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.swatch(Palette.neutral[100]))
                    .frame(width: 40, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.swatch(Palette.neutral[700])))
                Text("5 times to unlock")
            }
            .font(.system(size: 15))
            .foregroundStyle(Theme.textSecondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Press Escape 5 times to unlock")
            EscDots(count: state.escCount, size: 16)
            Text("Unlocks by itself in \(countdown) · mouse and trackpad still work")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
            Button("Unlock", action: state.unlock)
                .buttonStyle(.nook(.secondary))
        }
        .multilineTextAlignment(.center)
        .padding(Theme.space(9))
    }

    private var small: some View {
        VStack(spacing: Theme.space(2)) {
            EscDots(count: state.escCount, size: 7)
            Text("esc ×5 to unlock · \(countdown)")
                .foregroundStyle(Theme.swatch(Palette.neutral[500]))
                .monospacedDigit()
                .accessibilityLabel("Press Escape 5 times to unlock. Unlocks by itself in \(countdown)")
            if state.secureInputWarning { warning }
            Button(action: state.unlock) {
                Text("Unlock")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.swatch(Palette.neutral[400]))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Pill().fill(Theme.swatch(Palette.neutral[900])))
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
    }

    private var warning: some View {
        Text("A password field in another app has secure input on: keys typed into it may not be blocked.")
            .font(.system(size: state.blackScreen ? 12 : 13))
            .foregroundStyle(state.blackScreen ? Theme.textSecondary : Theme.accentText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: state.blackScreen ? 520 : 380)
    }

    private var countdown: String {
        let seconds = max(0, Int(state.remaining.rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// The Esc presses counted so far, filled from the left.
private struct EscDots: View {
    let count: Int
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.7) {
            ForEach(0..<KeyboardLockSession.requiredEscapePresses, id: \.self) { index in
                Circle()
                    .fill(index < count ? Theme.accent : Theme.divider)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(count) of \(KeyboardLockSession.requiredEscapePresses) Esc presses")
    }
}

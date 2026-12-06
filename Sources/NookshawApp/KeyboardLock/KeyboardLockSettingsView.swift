import SwiftUI

/// Settings → Keyboard Lock: black screen, the safety timeout, the optional shortcut (off by default), and what macOS
/// lets no app block.
struct KeyboardLockSettingsView: View {
    @Bindable var state: SettingsState
    @State private var settings = KeyboardLockSettings.load()
    /// The shortcut as registered; `hotkeys.combo` isn't observable, so it's kept here after each change.
    @State private var combo: KeyCombo?

    var body: some View {
        let app = state.app
        SettingsCards {
            GroupCard {
                SettingToggle("Black screen while locked",
                              description: "Dust and smudges show best on black.",
                              isOn: Binding(get: { settings.blackScreen }, set: { on in
                                  KeyboardLockSettings.save(blackScreen: on)
                                  settings.blackScreen = on
                              }))
                SettingRow("Unlock by itself after",
                           description: "A safety net. Esc 5× or the Unlock button ends it sooner.") {
                    NookSelect("Unlock by itself after", selection: Binding(get: { settings.timeout }, set: { seconds in
                        KeyboardLockSettings.save(timeout: seconds)
                        settings.timeout = KeyboardLockSettings.clamped(seconds)
                    }), options: KeyboardLockSettings.timeoutChoices
                        + (KeyboardLockSettings.timeoutChoices.contains(settings.timeout) ? [] : [settings.timeout]),
                    title: Self.duration)
                }
                SettingRow("Lock shortcut",
                           description: "Optional. Starts a lock from any app.") {
                    HStack(alignment: .top, spacing: 8) {
                        ShortcutRecorder(combo: combo, apply: { new in
                            let problem = app.setHotkey(new, for: .keyboardLock)
                            if problem == nil { combo = new }
                            return problem
                        }, listening: { app.hotkeyRecording($0) })
                        if combo != nil {
                            Button("Off") {
                                if app.setHotkey(nil, for: .keyboardLock) == nil { combo = nil }
                            }
                            .buttonStyle(.nook(.secondary, size: .small))
                            .frame(height: 30)
                        }
                    }
                }
            }
            GroupCard("What can't be blocked", footnote: "Needs Accessibility access, asked for the first time you lock.") {
                CardRow(verticalPadding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(KeyboardLockLimits.items, id: \.self) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                                    .accessibilityHidden(true)
                                Text(item)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { combo = app.hotkeys.combo(.keyboardLock) }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(Int(seconds)) seconds"
            : seconds == 60 ? "1 minute"
            : seconds.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(seconds / 60)) minutes"
            : String(format: "%d:%02d minutes", Int(seconds) / 60, Int(seconds) % 60)
    }
}

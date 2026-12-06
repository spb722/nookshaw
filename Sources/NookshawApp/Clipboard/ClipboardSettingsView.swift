import AppKit
import NookshawKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Clipboard: recording on/off and pause, how long items are kept, the apps never recorded, reading text in
/// copied pictures, the window's shortcut, and Clear History. Every change applies at once.
struct ClipboardSettingsView: View {
    @Bindable var state: SettingsState
    /// The shortcut shown: `HotkeyCenter` isn't observable, so it's kept here and updated when a change took.
    @State private var combo: KeyCombo?
    @State private var comboLoaded = false

    var body: some View {
        let clipboard = state.app.clipboard!
        let settings = clipboard.settings
        SettingsCards {
            GroupCard(footnote: "Pinned items are kept until you delete them. History is left out of Time Machine and "
                          + "Spotlight.") {
                SettingToggle("Keep a history of what you copy",
                              description: "Text, links, pictures and files (as references), on this Mac only. Copies "
                                  + "that password managers mark as secret are never saved.",
                              isOn: Binding(get: { settings.enabled }, set: { clipboard.setEnabled($0) }))
                SettingToggle("Pause recording", isOn: Binding(get: { settings.paused }, set: { clipboard.setPaused($0) }))
                    .disabled(!settings.enabled)
                SettingRow("Keep items for") {
                    NookSelect("Keep items for", selection: Binding(get: { settings.retention },
                                                                    set: { clipboard.setRetention($0) }),
                               options: [ClipRetention.oneDay, .sevenDays, .thirtyDays, .ninetyDays, .forever]) { $0.title }
                }
                SettingToggle("Read text in copied pictures",
                              description: "So search finds a screenshot by its words. Runs later, on power.",
                              isOn: Binding(get: { settings.ocr }, set: { clipboard.setOCR($0) }))
                SettingRow("Stored in") {
                    LocationLabel(path: settings.directory.path, showsIcon: false, reveal: true)
                }
            }
            GroupCard("Shortcut & paste") {
                SettingRow("Clipboard shortcut",
                           description: "Opens the clipboard window from any app. A combination another app uses, "
                               + "like ⇧⌘V, stops working there.") {
                    VStack(alignment: .trailing, spacing: 4) {
                        ShortcutRecorder(combo: combo, apply: { new in
                            let problem = state.app.setHotkey(new, for: .clipboard)
                            if problem == nil { combo = new }
                            return problem
                        }, listening: { state.app.hotkeyRecording($0) })
                        if combo != nil {
                            Button("Turn Off") {
                                if state.app.setHotkey(nil, for: .clipboard) == nil { combo = nil }
                            }
                            .buttonStyle(.nook(.ghost, size: .small))
                        }
                    }
                }
                SettingRow("Paste into the app in front",
                           description: "Paste presses ⌘V for you, which needs Accessibility access. Without it, "
                               + "items are copied and you paste.") {
                    if AXIsProcessTrusted() {
                        NookTag("Allowed", style: .accent2, icon: .check)
                    } else {
                        HStack(spacing: 8) {
                            NookTag("Not allowed", style: .accent)
                            Button("Allow…") { clipboard.openPrivacySettings() }
                                .buttonStyle(.nook(.secondary, size: .small))
                                .help("Opens Privacy & Security → Accessibility")
                        }
                    }
                }
            }
            ExcludedAppsSection(clipboard: clipboard)
            GroupCard {
                SettingRow("Clear history",
                           description: "Delete every item and its saved pictures (pinned ones only if you choose).") {
                    Button("Clear History…") { clipboard.confirmClearHistory(in: state.window ?? NSApp.keyWindow) }
                        .buttonStyle(.nook(.secondary))
                }
            }
        }
        .onAppear {
            guard !comboLoaded else { return }
            comboLoaded = true
            combo = state.app.hotkeys.combo(.clipboard)
        }
    }
}

/// The apps whose copies are never recorded, each with its icon and bundle id.
private struct ExcludedAppsSection: View {
    let clipboard: ClipboardController

    var body: some View {
        GroupCard("Never record copies from", addTitle: "Add App…", add: pickApps) {
            ForEach(clipboard.settings.excludedApps, id: \.self) { id in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                let name = url.map { FileManager.default.displayName(atPath: $0.path) }
                    .map { ($0 as NSString).deletingPathExtension } ?? Self.knownNames[id] ?? id
                CardRow(verticalPadding: 10) {
                    HStack(spacing: 12) {
                        Group {
                            if let url {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable()
                                    .frame(width: 28, height: 28)
                            } else {
                                // Not installed: the mock's key tile, where the system's blank app icon would glare.
                                Image(nook: .keyRound)
                                    .nookIcon(size: 14)
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: 28, height: 28)
                                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Theme.surfaceRaised))
                            }
                        }
                        .accessibilityHidden(true)
                        Text(name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(id)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        RemoveButton("Record copies from \(name) again") {
                            clipboard.setExcludedApps(clipboard.settings.excludedApps.filter { $0 != id })
                        }
                    }
                }
            }
            if clipboard.settings.excludedApps.isEmpty {
                CardNote("None: copies from every app are recorded (secret-marked copies never are).")
            }
        }
    }

    /// Names for the default list's apps when they aren't installed.
    static let knownNames = [
        "com.agilebits.onepassword7": "1Password 7", "com.1password.1password": "1Password",
        "com.bitwarden.desktop": "Bitwarden", "org.keepassxc.keepassxc": "KeePassXC", "com.apple.Passwords": "Passwords",
        "com.apple.keychainaccess": "Keychain Access", "com.dashlane.dashlanephonefinal": "Dashlane",
        "com.lastpass.LastPass": "LastPass", "in.sinew.Enpass-Desktop": "Enpass",
    ]

    private func pickApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        panel.message = "Choose apps whose copies Nookshaw never records."
        let finish = { (response: NSApplication.ModalResponse) in
            guard response == .OK else { return }
            let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            clipboard.setExcludedApps(clipboard.settings.excludedApps + ids)
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else {
            finish(panel.runModal())
        }
    }
}

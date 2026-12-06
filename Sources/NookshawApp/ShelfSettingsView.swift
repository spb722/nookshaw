import AppKit
import SwiftUI

/// Settings → Drop Shelf: the optional shortcut (off until you set one) and where the shelf keeps its list.
struct ShelfSettingsView: View {
    @Bindable var state: SettingsState
    /// `hotkeys.combo` isn't observable: the shown combination is kept here and updated when a change goes through.
    @State private var combo: KeyCombo?
    @State private var problem: String?

    var body: some View {
        let app = state.app
        SettingsCards {
            GroupCard(footnote: "Files stay where they are; the shelf drags out copies. Text and images you drop are "
                          + "saved as small files only you can read, until you remove them.") {
                SettingRow("Drop Shelf shortcut",
                           description: "Shows or hides the shelf from any app.") {
                    VStack(alignment: .trailing, spacing: 4) {
                        ShortcutRecorder(combo: combo, apply: { new in
                            let problem = app.setHotkey(new, for: .dropShelf)
                            if problem == nil { combo = new }
                            return problem
                        }, listening: { app.hotkeyRecording($0) })
                        .id(combo?.spec ?? "off")
                        if combo != nil {
                            Button("Turn Off") {
                                problem = app.setHotkey(nil, for: .dropShelf)
                                if problem == nil { combo = nil }
                            }
                            .buttonStyle(.nook(.ghost, size: .small))
                        }
                    }
                }
                if let problem {
                    ProblemRow(text: problem)
                }
                SettingRow("Kept in") {
                    LocationLabel(path: app.shelf.settings.directory.path, showsIcon: false, reveal: true)
                }
            }
        }
        .onAppear { combo = app.hotkeys.combo(.dropShelf) }
    }
}

import AppKit
import NookshawKit
import SwiftUI

/// Settings → Duplicates: Find Duplicates…, how strict look-alikes are, and the folders whose copy is the one to keep.
struct DuplicatesSettingsView: View {
    @Bindable var state: SettingsState

    var body: some View {
        let duplicates = state.app.duplicates!
        SettingsCards {
            GroupCard {
                SettingRow("Duplicate finder",
                           description: "Looks for copies among indexed files only when you press Scan. Chosen "
                               + "files go to the Trash after a check, never deleted.") {
                    Button("Find Duplicates…") { duplicates.show() }
                        .buttonStyle(.nook(.primary))
                }
                SettingRow("Look-alike pictures",
                           description: "Higher finds only resaves and resizes; lower also finds similar shots. "
                               + "Never ticked for you.") {
                    HStack(spacing: 10) {
                        NookSlider("Look-alike pictures",
                                   value: Binding(get: { Double(duplicates.threshold) },
                                                  set: { duplicates.threshold = Float(($0 * 100).rounded() / 100) }),
                                   in: DuplicateSettings.sliderRange, step: 0.01, minimumLabel: "Similar", maximumLabel: "Same",
                                   valueText: { String(format: "%.2f", $0) })
                            .frame(width: 220)
                        Text(String(format: "%.2f", duplicates.threshold))
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                            .accessibilityHidden(true)
                    }
                }
            }
            GroupCard("Prefer keeping files in", addTitle: "Add Folder…", add: {
                state.app.pickFolders(for: state.window ?? NSApp.keyWindow, prompt: "Prefer") { urls in
                    guard !urls.isEmpty else { return }
                    duplicates.setPreferredFolders(duplicates.preferredFolders + urls)
                }
            }, footnote: "When a copy is in one of these folders, it's the one suggested to keep. Otherwise it's the "
                + "oldest copy.") {
                ForEach(duplicates.preferredFolders, id: \.path) { folder in
                    FolderLocationRow(url: folder, removeLabel: "Remove \(folder.lastPathComponent)") {
                        duplicates.setPreferredFolders(duplicates.preferredFolders.filter { $0 != folder })
                    }
                }
                if duplicates.preferredFolders.isEmpty {
                    CardNote("No folders yet: the oldest copy is the one suggested to keep.")
                }
            }
        }
    }
}

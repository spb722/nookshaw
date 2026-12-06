import AppKit
import NookshawKit
import SwiftUI

/// Where a file or folder is, short: "files › screenshots" inside an indexed folder (`root`), else
/// "~/Library/…/Nookshaw/Index". The full path is the tooltip and what VoiceOver reads; `reveal` adds a Show in Finder
/// button.
struct LocationLabel: View {
    /// The file or folder, in full.
    let path: String
    /// The indexed folder `path` is in, for a breadcrumb; nil abbreviates the path instead.
    var root: String?
    var showsIcon = true
    var reveal = false

    init(path: String, root: String? = nil, showsIcon: Bool = true, reveal: Bool = false) {
        self.path = path
        self.root = root
        self.showsIcon = showsIcon
        self.reveal = reveal
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                if showsIcon {
                    Image(nook: .folder).nookIcon(size: 11, weight: .medium).accessibilityHidden(true)
                }
                Text(short)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(path)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(short)
            .accessibilityValue(path)
            if reveal {
                NookIconButton(.folderOpen, label: "Show in Finder", size: .small) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
    }

    /// The text shown.
    var short: String {
        if let root { LocationText.breadcrumb(path: path, root: root) }
        else { LocationText.abbreviated(path: path, home: NSHomeDirectory()) }
    }
}

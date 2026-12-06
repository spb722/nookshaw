import SwiftUI

/// The reference design's Lucide icons, by their Lucide name, each mapped to the closest SF Symbol that macOS 14 has.
/// No Lucide assets are bundled; draw them with `Image(nook:)` and `.nookIcon()`.
enum NookIcon: String, CaseIterable {
    case arrowRight = "arrow-right"
    case arrowUpRight = "arrow-up-right"
    case audioLines = "audio-lines"
    case calendar
    case check
    case chevronDown = "chevron-down"
    case chevronRight = "chevron-right"
    case chevronsUpDown = "chevrons-up-down"
    case circleCheck = "circle-check"
    case circleDot = "circle-dot"
    case circleMinus = "circle-minus"
    case circleX = "circle-x"
    case clipboard
    case cloudUpload = "cloud-upload"
    case code
    case copy
    case download
    case eye
    case file
    case fileSearch = "file-search"
    case fileText = "file-text"
    case fileX = "file-x"
    case film
    case folder
    case folderOpen = "folder-open"
    case folderSearch = "folder-search"
    case hand
    case hardDrive = "hard-drive"
    case image
    case inbox
    case info
    case keyRound = "key-round"
    case keyboard
    case laptop
    case layers
    case link
    case minus
    case panelRight = "panel-right"
    case pause
    case pin
    case play
    case plus
    case refreshCw = "refresh-cw"
    case scan
    case scanEye = "scan-eye"
    case search
    case settings
    case sheet
    case shieldCheck = "shield-check"
    case sparkles
    case stickyNote = "sticky-note"
    case text
    case textSearch = "text-search"
    case thermometer
    case trash2 = "trash-2"
    case triangleAlert = "triangle-alert"
    case video

    /// The SF Symbol drawn for this icon.
    var symbolName: String {
        switch self {
        case .arrowRight: "arrow.right"
        case .arrowUpRight: "arrow.up.right"
        case .audioLines: "waveform"
        case .calendar: "calendar"
        case .check: "checkmark"
        case .chevronDown: "chevron.down"
        case .chevronRight: "chevron.right"
        case .chevronsUpDown: "chevron.up.chevron.down"
        case .circleCheck: "checkmark.circle"
        case .circleDot: "record.circle"
        case .circleMinus: "minus.circle"
        case .circleX: "xmark.circle"
        case .clipboard: "clipboard"
        case .cloudUpload: "icloud.and.arrow.up"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .copy: "square.on.square"
        case .download: "square.and.arrow.down"
        case .eye: "eye"
        case .file: "doc"
        case .fileSearch: "doc.text.magnifyingglass"
        case .fileText: "doc.text"
        case .fileX: "doc.questionmark"                  // a clipboard item whose file is gone; SF has no doc-with-x
        case .film: "film"
        case .folder: "folder"
        case .folderOpen: "folder"                       // SF has no open folder; the outline, as the stroked set
        case .folderSearch: "folder"                     // Show in Finder; no SF folder has a magnifier (to 2026)
        case .hand: "hand.raised"
        case .hardDrive: "internaldrive"
        case .image: "photo"
        case .inbox: "tray.and.arrow.down"
        case .info: "info.circle"
        case .keyRound: "key"
        case .keyboard: "keyboard"
        case .laptop: "laptopcomputer"
        case .layers: "square.stack.3d.up"
        case .link: "link"
        case .minus: "minus"
        case .panelRight: "sidebar.right"
        case .pause: "pause"
        case .pin: "pin"
        case .play: "play"
        case .plus: "plus"
        case .refreshCw: "arrow.clockwise"
        case .scan: "viewfinder"
        case .scanEye: "eye.square"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        case .sheet: "tablecells"
        case .shieldCheck: "checkmark.shield"
        case .sparkles: "sparkles"
        case .stickyNote: "doc.plaintext"                // an outline; `note.text` is a filled card
        case .text: "text.alignleft"
        case .textSearch: "text.magnifyingglass"
        // Lucide's plain tube: `.variable` has no scale ticks but needs macOS 15; `thermometer` draws them on 14.
        case .thermometer: if #available(macOS 15, *) { "thermometer.variable" } else { "thermometer" }
        case .trash2: "trash"
        case .triangleAlert: "exclamationmark.triangle"
        case .video: "video"
        }
    }
}

extension Image {
    /// The SF Symbol for one of the design's icons.
    init(nook icon: NookIcon) {
        self.init(systemName: icon.symbolName)
    }
}

extension View {
    /// The design's icon weight: SF Symbols at `.semibold` and rounded, nearer the mock's 2.75 Lucide stroke. Drawn
    /// monochrome, one tone like the mock's strokes; `hierarchical: true` softens a symbol's secondary layers instead,
    /// for the rare icon that wants them (hierarchical faded clouds, tubes and back sheets everywhere it was the default).
    func nookIcon(size: CGFloat = 14, weight: Font.Weight = .semibold, hierarchical: Bool = false) -> some View {
        font(.system(size: size, weight: weight, design: .rounded))
            .symbolRenderingMode(hierarchical ? .hierarchical : .monochrome)
    }
}

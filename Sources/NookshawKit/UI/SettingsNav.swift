/// Portable sidebar metadata. The app resolves a pane's raw value to its own `SettingsTab`.
public enum SettingsNav {
    public enum Group: String, CaseIterable, Sendable {
        case search = "Search"
        case everydayTools = "Everyday tools"
        case optional = "Optional"
    }

    public struct Pane: Equatable, Sendable, Identifiable {
        public let rawValue: String
        public let group: Group
        /// Position within the group, starting at zero.
        public let order: Int
        public let title: String
        public let symbol: String
        public var id: String { rawValue }
    }

    /// The symbols are the mock's outline glyphs: Drop Shelf is `tray`, the outline inbox, because
    /// `tray.and.arrow.down` and `doc.on.clipboard` draw filled layers.
    public static let panes: [Pane] = [
        Pane(rawValue: "general", group: .search, order: 0, title: "General", symbol: "gearshape"),
        Pane(rawValue: "folders", group: .search, order: 1, title: "Folders", symbol: "folder"),
        Pane(rawValue: "code", group: .search, order: 2, title: "Code", symbol: "chevron.left.forwardslash.chevron.right"),
        Pane(rawValue: "storage", group: .search, order: 3, title: "Storage & Privacy", symbol: "internaldrive"),
        Pane(rawValue: "clipboard", group: .everydayTools, order: 0, title: "Clipboard", symbol: "clipboard"),
        Pane(rawValue: "shelf", group: .everydayTools, order: 1, title: "Drop Shelf", symbol: "tray"),
        Pane(rawValue: "meetings", group: .everydayTools, order: 2, title: "Meetings", symbol: "calendar"),
        Pane(rawValue: "keyboardLock", group: .everydayTools, order: 3, title: "Keyboard Lock", symbol: "keyboard"),
        Pane(rawValue: "duplicates", group: .everydayTools, order: 4, title: "Duplicates", symbol: "square.on.square"),
        Pane(rawValue: "ai", group: .optional, order: 0, title: "AI", symbol: "sparkles"),
    ]

    public static func panes(in group: Group) -> [Pane] {
        panes.filter { $0.group == group }
    }
}

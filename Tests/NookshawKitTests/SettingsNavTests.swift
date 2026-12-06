import Foundation
import Testing
@testable import NookshawKit

@Suite struct SettingsNavTests {
    @Test func groupsAndPaneOrder() {
        #expect(SettingsNav.Group.allCases.map(\.rawValue) == ["Search", "Everyday tools", "Optional"])
        #expect(SettingsNav.panes(in: .search).map(\.rawValue) == ["general", "folders", "code", "storage"])
        #expect(SettingsNav.panes(in: .everydayTools).map(\.rawValue)
                == ["clipboard", "shelf", "meetings", "keyboardLock", "duplicates"])
        #expect(SettingsNav.panes(in: .optional).map(\.rawValue) == ["ai"])
        for group in SettingsNav.Group.allCases {
            let panes = SettingsNav.panes(in: group)
            #expect(panes.map(\.order) == Array(panes.indices))
        }
    }

    @Test func titlesAndSymbols() {
        #expect(SettingsNav.panes.map(\.title) == ["General", "Folders", "Code", "Storage & Privacy", "Clipboard",
                                                "Drop Shelf", "Meetings", "Keyboard Lock", "Duplicates", "AI"])
        #expect(SettingsNav.panes.map(\.symbol) == ["gearshape", "folder", "chevron.left.forwardslash.chevron.right",
                                                 "internaldrive", "clipboard", "tray",
                                                 "calendar", "keyboard", "square.on.square", "sparkles"])
    }

    @Test func everyAppSettingsRawValueAppearsExactlyOnce() throws {
        // Read the app's enum as source so this contract test stays portable and never imports AppKit.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/NookshawApp/SettingsWindow.swift"),
                                encoding: .utf8)
        let declaration = try #require(source.range(of: "enum SettingsTab: String, CaseIterable {"))
        let body = source[declaration.upperBound...].prefix { $0 != "}" }
        let rawValues = body.split(separator: "\n").flatMap { line -> [String] in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("case "), !line.contains(":") else { return [] }
            return line.dropFirst(5).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        #expect(!rawValues.isEmpty)
        #expect(Set(SettingsNav.panes.map(\.rawValue)) == Set(rawValues))
        #expect(SettingsNav.panes.count == rawValues.count)
        #expect(Set(SettingsNav.panes.map(\.id)).count == SettingsNav.panes.count)
    }
}

import Testing
@testable import NookshawKit

@Suite struct KeyNamesTests {
    @Test func namesKnownCaps() {
        #expect(KeyNames.spoken(["⇧", "⌘", "Space"]) == "Shift Command Space")
        #expect(KeyNames.spoken(["⌘", "↩"]) == "Command Return")
        #expect(KeyNames.spoken(["esc"]) == "Escape")
        #expect(KeyNames.spoken(["ESC"]) == "Escape")
        #expect(KeyNames.spoken(["␣"]) == "Space")
    }

    @Test func spellsCombinedCapsGlyphByGlyph() {
        #expect(KeyNames.spoken(["⌘↩"]) == "Command Return")
        #expect(KeyNames.spoken(["⌘C"]) == "Command C")
        #expect(KeyNames.spoken(["⌘c"]) == "Command C")
        #expect(KeyNames.spoken(["⇧⌘P"]) == "Shift Command P")
        #expect(KeyNames.spoken(["↩"]) == "Return")
    }

    @Test func leavesWordsAndLettersAsWritten() {
        #expect(KeyNames.spoken(["Space"]) == "Space")
        #expect(KeyNames.spoken(["Tab"]) == "Tab")
        #expect(KeyNames.spoken(["K"]) == "K")
        #expect(KeyNames.spoken(["F5"]) == "F5")
        #expect(KeyNames.spoken([]) == "")
    }
}

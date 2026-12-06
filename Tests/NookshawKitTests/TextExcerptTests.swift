import Testing
@testable import NookshawKit

@Suite struct TextExcerptTests {
    @Test func whitespaceAndEmptyText() {
        #expect(TextExcerpt.firstLines("  First\tline\r\n\n second\u{00a0}line  ", maxChars: 100) == "First line second line")
        #expect(TextExcerpt.firstLines(" \n\t ", maxChars: 20) == "")
        #expect(TextExcerpt.firstLines("", maxChars: 20) == "")
    }

    @Test func limitsIncludeTheEllipsis() {
        #expect(TextExcerpt.firstLines("First line", maxChars: 10) == "First line")
        #expect(TextExcerpt.firstLines("First line", maxChars: 9) == "First li…")
        #expect(TextExcerpt.firstLines("First line", maxChars: 7) == "First…")
        #expect(TextExcerpt.firstLines("First line", maxChars: 1) == "…")
        #expect(TextExcerpt.firstLines("First line", maxChars: 0) == "")
        #expect(TextExcerpt.firstLines("First line", maxChars: -1) == "")
    }

    @Test func unicodeCharactersStayWhole() {
        #expect(TextExcerpt.firstLines("🧑🏽‍💻 e\u{301} 日本語", maxChars: 5) == "🧑🏽‍💻 e\u{301}…")
        #expect(TextExcerpt.firstLines("資料\n 写真", maxChars: 20) == "資料 写真")
    }

    @Test func pathTextIsNotRewritten() {
        #expect(TextExcerpt.firstLines(#"C:\Users\me\資料\notes.txt"#, maxChars: 100) == #"C:\Users\me\資料\notes.txt"#)
    }

    @Test func whitespaceAtTheLimitDoesNotCreateFalseOverflow() {
        #expect(TextExcerpt.firstLines("First \n\t ", maxChars: 5) == "First")
        #expect(TextExcerpt.firstLines("First \n\t line", maxChars: 5) == "Firs…")
        #expect(TextExcerpt.firstLines("First \n\t line", maxChars: 6) == "First…")
        #expect(TextExcerpt.firstLines("First \n\t line", maxChars: 7) == "First…")
        #expect(TextExcerpt.firstLines("A B", maxChars: 1) == "…")
    }

    @Test func largeClipboardTextKeepsOnlyTheExcerpt() {
        let text = "  First\nline " + String(repeating: "🧑🏽‍💻資料 ", count: 200_000)
        #expect(TextExcerpt.firstLines(text, maxChars: 10) == "First lin…")
    }
}

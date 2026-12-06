import Foundation
import Testing
@testable import NookshawKit

@Suite struct RenameSuggestionTests {
    let shot = "Screenshot 2026-10-17 at 10.42.png"

    @Test func keepsTheExtensionAndMakesAHyphenatedName() {
        #expect(RenameSuggestion.sanitize("stripe-dashboard-error", original: shot) == "stripe-dashboard-error.png")
        #expect(RenameSuggestion.sanitize("Stripe Dashboard Error", original: shot) == "stripe-dashboard-error.png")
        #expect(RenameSuggestion.sanitize("stripe_dashboard  error!!", original: "a.PDF") == "stripe-dashboard-error.PDF")
        #expect(RenameSuggestion.sanitize("notes", original: "Makefile") == "notes")   // no extension to keep
    }

    @Test func dropsTheModelsChatter() {
        #expect(RenameSuggestion.sanitize("Name: \"stripe-error\"", original: shot) == "stripe-error.png")
        #expect(RenameSuggestion.sanitize("\n\n`stripe-error.png`\nThis name describes…", original: shot)
                == "stripe-error.png")
        #expect(RenameSuggestion.sanitize("- **invoice march**", original: "x.pdf") == "invoice-march.pdf")
        // An extension the model made up goes too: the file's own stays.
        #expect(RenameSuggestion.sanitize("stripe-error.jpg", original: shot) == "stripe-error.png")
    }

    @Test func oddCharactersBecomeHyphens() {
        #expect(RenameSuggestion.sanitize("../../etc/passwd", original: "a.txt") == "etc-passwd.txt")
        #expect(RenameSuggestion.sanitize("a/b:c\\d*e?f\"g<h>i|j", original: "z.txt") == "a-b-c-d-e-f-g-h-i-j.txt")
        #expect(RenameSuggestion.sanitize(".hidden file", original: "z.txt") == "hidden-file.txt")
        #expect(RenameSuggestion.sanitize("Café menu 2026", original: "m.jpg") == "café-menu-2026.jpg")
        #expect(RenameSuggestion.sanitize("tab\there\u{0}null", original: "m.jpg") == "tab-here-null.jpg")
    }

    @Test func otherScriptsKeepTheirLetters() {
        // Bengali vowel signs are marks, not letters: they must stay inside their words.
        #expect(RenameSuggestion.sanitize("কলকাতায় ভ্রমণ", original: "x.pdf") == "কলকাতায়-ভ্রমণ.pdf")
        #expect(RenameSuggestion.sanitize("فاتورة الكهرباء", original: "x.pdf") == "فاتورة-الكهرباء.pdf")
    }

    @Test func nothingUsableGivesNoSuggestion() {
        #expect(RenameSuggestion.sanitize("", original: shot) == nil)
        #expect(RenameSuggestion.sanitize("!!! ??? ...", original: shot) == nil)
        #expect(RenameSuggestion.sanitize("\n \n", original: shot) == nil)
    }

    @Test func longNamesAreCutAtAWord() {
        let long = (1...30).map { "word\($0)" }.joined(separator: " ")
        let name = try! #require(RenameSuggestion.sanitize(long, original: "a.pdf"))
        let base = (name as NSString).deletingPathExtension
        #expect(base.count <= RenameSuggestion.maxLength)
        #expect(name.hasSuffix(".pdf"))
        #expect(!base.hasSuffix("-"))
        #expect(base.split(separator: "-").allSatisfy { $0.hasPrefix("word") && $0.count > 4 })   // no half word
        let oneWord = String(repeating: "a", count: 100)
        #expect(RenameSuggestion.sanitize(oneWord, original: "a.pdf") == String(repeating: "a", count: 60) + ".pdf")
    }

    @Test func aTakenNameGetsANumber() {
        let folder: Set<String> = ["stripe-error.png", "stripe-error-2.png", "other.png"]
        let taken = { (name: String) in folder.contains(name.lowercased()) }
        #expect(RenameSuggestion.sanitize("stripe error", original: shot, taken: taken) == "stripe-error-3.png")
        #expect(RenameSuggestion.sanitize("Other", original: shot, taken: taken) == "other-2.png")   // any case
        #expect(RenameSuggestion.sanitize("fresh name", original: shot, taken: taken) == "fresh-name.png")
    }

    @Test func theFilesOwnNameIsNotAConflict() {
        let taken = { (name: String) in name == "stripe-error.png" }
        #expect(RenameSuggestion.sanitize("stripe error", original: "stripe-error.png", taken: taken)
                == "stripe-error.png")
    }

    @Test func theNumberNeverPushesPastTheLimit() {
        let base = String(repeating: "b", count: 60)
        let taken = { (name: String) in name == base + ".txt" }
        let name = RenameSuggestion.unique(base, extension: "txt", taken: taken)
        #expect(name == String(repeating: "b", count: 58) + "-2.txt")
    }
}

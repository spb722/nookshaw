import Foundation
import Testing
@testable import NookshawKit

/// What the terminal and Summarize read of a clip (`ClipText`): one-line previews cut to 80 characters, everything
/// with `--full`, and Summarize with `FakeLLM` over a short item, a long one, a picture's words, and items without
/// text that ask no model.
@Suite struct ClipTextTests {
    @Test func previewsAreOneLineOfAtMost80Characters() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let long = String(repeating: "word ", count: 40)
        let short = try #require(try store.insert(text: "  \nFirst line\nsecond line"))
        let wide = try #require(try store.insert(text: long))
        let link = try #require(try store.insert(url: URL(string: "https://example.com/a")!))
        let files = try #require(try store.insert(files: [URL(fileURLWithPath: "/tmp/a/Q3 invoice.pdf"),
                                                          URL(fileURLWithPath: "/tmp/a/notes.md")]))
        #expect(ClipText.preview(short) == "First line…")
        #expect(ClipText.full(short) == "  \nFirst line\nsecond line")
        #expect(ClipText.preview(wide).count == ClipText.previewLength && ClipText.preview(wide).hasSuffix("…"))
        #expect(ClipText.full(wide) == long)
        #expect(ClipText.preview(link) == "https://example.com/a")
        #expect(ClipText.preview(files) == "Q3 invoice.pdf, notes.md")
        #expect(ClipText.full(files) == "/tmp/a/Q3 invoice.pdf\n/tmp/a/notes.md")
        for clip in [short, wide, link, files] { #expect(!ClipText.preview(clip).contains("\n")) }
    }

    @Test func picturesShowTheirWords() throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let image = try #require(try store.insert(image: clipImage()))
        #expect(ClipText.preview(image) == "Image")
        #expect(ClipText.summaryText(image) == nil)
        try store.setOCRText(id: image.id, text: "Error 502: Bad Gateway")
        let read = try #require(try store.item(id: image.id))
        #expect(ClipText.preview(read) == "Image: Error 502: Bad Gateway")
        #expect(ClipText.summaryText(read) == "Error 502: Bad Gateway")
    }

    @Test func summarizingAShortClipIsOneRequest() async throws {
        let context = try ClipTestContext()
        let clip = try #require(try context.store().insert(text: "The rent for flat 4 is due on the 1st of each month."))
        let fake = FakeLLM(replies: ["Rent is due on the 1st."])
        let text = try #require(ClipText.summaryText(clip))
        let result = try await Summarize.run(name: "Clipboard item, 10:42", text: text, provider: fake)
        #expect(result.text == "Rent is due on the 1st." && result.parts == 1 && !result.noText)
        #expect(fake.requests.count == 1)
        #expect(fake.requests[0].map(\.content).joined().contains("The rent for flat 4 is due"))
    }

    @Test func summarizingALongClipIsMappedThenReduced() async throws {
        let context = try ClipTestContext()
        let long = (1...60).map { "Paragraph \($0) of the copied report talks about the budget." }
            .joined(separator: String(repeating: " filler", count: 30) + "\n")
        let clip = try #require(try context.store().insert(text: long))
        let fake = FakeLLM(contextTokens: 1024) { messages in
            messages[0].content.contains("combine") ? "The whole report." : "Part summary."
        }
        let result = try await Summarize.run(name: "Clipboard item", text: try #require(ClipText.summaryText(clip)),
                                             provider: fake)
        #expect(result.text == "The whole report." && result.parts > 1)
        #expect(fake.requests.count > result.parts)
    }

    @Test func clipsWithoutTextAskNoModel() async throws {
        let context = try ClipTestContext()
        let store = try context.store()
        let clips = [try store.insert(url: URL(string: "https://example.com/report")!),
                     try store.insert(files: [URL(fileURLWithPath: "/tmp/a/photo.jpg")]),
                     try store.insert(image: clipImage("another picture")),
                     try store.insert(text: " \n\t ")].compactMap { $0 }
        #expect(clips.count == 4)
        let fake = FakeLLM(replies: ["anything"])
        for clip in clips {
            #expect(ClipText.summaryText(clip) == nil)
            let result = try await Summarize.run(name: "Clipboard item", text: ClipText.summaryText(clip) ?? "",
                                                 provider: fake)
            #expect(result.noText && result.text == SummaryResult.noTextMessage)
        }
        #expect(fake.requests.isEmpty)
    }

    /// Clips stay on the Mac: only the local model may summarize one; every cloud provider is refused with one line.
    @Test func onlyTheLocalModelSummarizesClips() {
        #expect(ClipText.summaryRefusal(.local) == nil)
        for provider in AIProviderKind.allCases where provider.isCloud {
            #expect(ClipText.summaryRefusal(provider) == ClipText.cloudSummaryRefusal)
        }
        #expect(!ClipText.cloudSummaryRefusal.contains("\n"))
    }
}

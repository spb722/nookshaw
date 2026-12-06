import Foundation

/// A passage Ask gives the model, and the search hit it came from: what a citation opens (the page, moment or line).
public struct AskPassage: Sendable {
    public let passage: Passage
    public let hit: SearchHit
    /// The segment the text is from (the hit's own, or another of the file's when the hit's has no text).
    public let segment: SegmentKind
    public let loc: Double?
    public let locEnd: Double?

    public init(passage: Passage, hit: SearchHit, segment: SegmentKind, loc: Double?, locEnd: Double?) {
        self.passage = passage
        self.hit = hit
        self.segment = segment
        self.loc = loc
        self.locEnd = locEnd
    }

    public var number: Int { passage.number }
    public var path: String { hit.path }
}

/// A `[n]` in an answer that names a passage that was given.
public struct Citation: Sendable, Equatable {
    public let number: Int
    public let path: String
    public let fileName: String
    public let place: String
}

/// An answer as it's shown: text, and the citations in it that are links. A `[n]` that names no passage stays plain
/// text, never a link.
public enum AnswerPart: Sendable, Equatable {
    case text(String)
    case citation(Citation)
}

/// What Ask says.
public struct AskAnswer: Sendable {
    /// The model's reply as it came (empty when no model was asked).
    public let text: String
    public let parts: [AnswerPart]
    /// Each passage cited, once, in the order first cited.
    public let citations: [Citation]
    /// "Not found in your files": no passages, the model said NOT_FOUND, or it cited nothing it was given.
    public let notFound: Bool
    /// The files Ask looked at, for "Not found" (the closest files) and the sources list.
    public let lookedAt: [String]
    /// Which model answered; nil when none was asked (empty retrieval).
    public let provider: String?
    public let stopped: Bool
}

/// Maps the `[n]` of an answer back to the passages Ask gave: numbers out of range are dropped, `[2, 3]` and `[2][3]`
/// both count.
public enum CitationMapper {
    /// The passage numbers cited (1…`count`), in order, each once.
    public static func numbers(in answer: String, count: Int) -> [Int] {
        var found: [Int] = []
        for (_, numbers) in brackets(in: answer) {
            for number in numbers where (1...max(1, count)).contains(number) && count > 0 && !found.contains(number) {
                found.append(number)
            }
        }
        return found
    }

    public static func citations(in answer: String, passages: [AskPassage]) -> [Citation] {
        numbers(in: answer, count: passages.count).map { citation(passages[$0 - 1]) }
    }

    /// The answer cut into text and citation links. A bracket that names a passage becomes one link per number; one
    /// that names none stays as it was written.
    public static func parts(of answer: String, passages: [AskPassage]) -> [AnswerPart] {
        var parts: [AnswerPart] = []
        var cursor = answer.startIndex
        func text(_ upTo: String.Index) {
            guard cursor < upTo else { return }
            let piece = String(answer[cursor..<upTo])
            if case .text(let last) = parts.last {
                parts[parts.count - 1] = .text(last + piece)
            } else {
                parts.append(.text(piece))
            }
        }
        for (range, numbers) in brackets(in: answer) {
            let valid = numbers.filter { (1...max(1, passages.count)).contains($0) && !passages.isEmpty }
            guard !valid.isEmpty else { continue }
            text(range.lowerBound)
            parts += valid.map { .citation(citation(passages[$0 - 1])) }
            cursor = range.upperBound
        }
        text(answer.endIndex)
        return parts
    }

    static func citation(_ source: AskPassage) -> Citation {
        Citation(number: source.number, path: source.path, fileName: source.passage.fileName,
                 place: source.passage.place)
    }

    /// Every `[…]` that holds only numbers separated by commas, and the numbers.
    static func brackets(in answer: String) -> [(Range<String.Index>, [Int])] {
        var found: [(Range<String.Index>, [Int])] = []
        var rest = answer.startIndex
        while let open = answer[rest...].firstIndex(of: "[") {
            let inside = answer.index(after: open)
            guard let close = answer[inside...].firstIndex(of: "]") else { break }
            let numbers = answer[inside..<close].split(separator: ",").map {
                Int($0.trimmingCharacters(in: .whitespaces))
            }
            if !numbers.isEmpty, numbers.allSatisfy({ $0 != nil }) {
                found.append((open..<answer.index(after: close), numbers.compactMap { $0 }))
                rest = answer.index(after: close)
            } else {
                rest = inside
            }
        }
        return found
    }
}

/// Ask your files: Nookshaw's own search finds the passages, the model answers only from them and cites them, and what it
/// can't support is "Not found in your files". With no passages the model isn't asked at all.
public enum Ask {
    /// How many passages, and at most how many from one file (so one long file can't crowd out the rest).
    public static let maxPassages = 8
    public static let perFile = 2

    /// The passages for `hits`, best first: each hit's segment text (`text(segmentID)`), or when that has none (a
    /// picture matched by meaning) the file's first text (`fileText(path)`); hits with no text at all are left out.
    public static func passages(from hits: [SearchHit], segmentText: (Int64) -> SegmentText?,
                                fileText: (String) -> SegmentText?) -> [AskPassage] {
        var passages: [AskPassage] = []
        var perPath: [String: Int] = [:]
        var seen = Set<Int64>()
        for hit in hits where passages.count < maxPassages && perPath[hit.path, default: 0] < perFile {
            guard let segment = segmentText(hit.segmentID) ?? fileText(hit.path),
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(segment.id).inserted else { continue }
            perPath[hit.path, default: 0] += 1
            let passage = Passage(number: passages.count + 1, fileName: (hit.path as NSString).lastPathComponent,
                                  place: place(segment.kind, kind: hit.kind, loc: segment.loc, locEnd: segment.locEnd),
                                  text: segment.text)
            passages.append(AskPassage(passage: passage, hit: hit, segment: segment.kind, loc: segment.loc,
                                       locEnd: segment.locEnd))
        }
        return passages
    }

    /// Where in a file, as people say it: "p. 4", "at 12:05", "lines 10–24"; "" where a file has no places (a
    /// document's passages are numbered only inside Nookshaw).
    public static func place(_ segment: SegmentKind, kind: FileKind, loc: Double?, locEnd: Double?) -> String {
        guard let loc else { return "" }
        switch segment {
        case .page, .pageImage: return "p. \(Int(loc))"
        case .audio, .frame: return "at \(clock(loc))"
        case .lines:
            let end = Int(locEnd ?? loc)
            return end == Int(loc) ? "line \(Int(loc))" : "lines \(Int(loc))–\(end)"
        case .cells:
            let end = Int(locEnd ?? loc)
            return end == Int(loc) ? "cell \(Int(loc))" : "cells \(Int(loc))–\(end)"
        default: return ""
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The prompt, with passages cut down evenly when they don't all fit the model's context next to the answer.
    public static func prompt(_ question: String, passages: [AskPassage], provider: any LLMProvider) async throws -> Prompt {
        var prompt = PromptBuilder.ask(question, passages: passages.map(\.passage))
        var total = try await provider.countTokens(text(of: prompt))
        guard total + prompt.maxTokens > provider.contextTokens else { return prompt }
        let bare = try await provider.countTokens(text(of: PromptBuilder.ask(question, passages: passages.map {
            Passage(number: $0.number, fileName: $0.passage.fileName, place: $0.passage.place, text: "")
        })))
        let each = max(16, (provider.contextTokens - prompt.maxTokens - bare) / max(1, passages.count))
        let chunker = Chunker(budget: each) { Chunker.estimateTokens($0) }
        let cut = passages.map { source in
            Passage(number: source.number, fileName: source.passage.fileName, place: source.passage.place,
                    text: chunker.fitting(source.passage.text).first ?? "")
        }
        prompt = PromptBuilder.ask(question, passages: cut)
        total = try await provider.countTokens(text(of: prompt))
        guard total + prompt.maxTokens <= provider.contextTokens else {
            throw LLMError.tooLong(tokens: total + prompt.maxTokens, limit: provider.contextTokens)
        }
        return prompt
    }

    static func text(of prompt: Prompt) -> String {
        prompt.messages.map(\.content).joined(separator: "\n")
    }

    /// Asks `provider` about `passages`, streaming the reply into `onText` (the whole reply so far). No passages: "Not
    /// found" at once, without a model call. Cancelling the task stops the model; the answer so far comes back marked
    /// stopped.
    public static func run(_ question: String, passages: [AskPassage], provider: any LLMProvider,
                           onText: @Sendable (String) -> Void = { _ in }) async throws -> AskAnswer {
        let lookedAt = files(of: passages)
        guard !passages.isEmpty else {
            return AskAnswer(text: "", parts: [], citations: [], notFound: true, lookedAt: [], provider: nil,
                             stopped: false)
        }
        let prompt = try await prompt(question, passages: passages, provider: provider)
        var reply = ""
        var stopped = false
        do {
            for try await piece in provider.generate(prompt.messages, maxTokens: prompt.maxTokens,
                                                     temperature: prompt.temperature) {
                reply += piece
                onText(reply)
            }
        } catch is CancellationError {
            stopped = true
        }
        if Task.isCancelled { stopped = true }
        return answer(reply, passages: passages, provider: provider.label, stopped: stopped, lookedAt: lookedAt)
    }

    /// The reply judged: NOT_FOUND, or an answer that cites no passage it was given, is "Not found in your files".
    public static func answer(_ reply: String, passages: [AskPassage], provider: String?, stopped: Bool = false,
                              lookedAt: [String]? = nil) -> AskAnswer {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let citations = CitationMapper.citations(in: trimmed, passages: passages)
        let saysNotFound = trimmed.uppercased().hasPrefix(PromptBuilder.notFound)
        let notFound = !stopped && (saysNotFound || citations.isEmpty)
        return AskAnswer(text: trimmed, parts: notFound ? [] : CitationMapper.parts(of: trimmed, passages: passages),
                         citations: notFound ? [] : citations, notFound: notFound,
                         lookedAt: lookedAt ?? files(of: passages), provider: provider, stopped: stopped)
    }

    /// While the reply may still turn out to be NOT_FOUND, it isn't shown (the UI shows "Thinking…").
    public static func mayBeNotFound(_ partial: String) -> Bool {
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return PromptBuilder.notFound.hasPrefix(trimmed) || trimmed.hasPrefix(PromptBuilder.notFound)
    }

    /// The passages' files, each once, best first.
    public static func files(of passages: [AskPassage]) -> [String] {
        var files: [String] = []
        for source in passages where !files.contains(source.path) { files.append(source.path) }
        return files
    }
}

extension SearchHit {
    /// A place in a file as a hit pointing there (a citation's passage, a quote's page), for the app's open code.
    public static func place(path: String, kind: FileKind, segment: SegmentKind, loc: Double?,
                             locEnd: Double? = nil) -> SearchHit {
        SearchHit(path: path, kind: kind, score: 1, z: nil, cosine: nil, keywordRank: nil, segment: segment,
                  segmentID: 0, loc: loc, locEnd: locEnd, excerpt: nil, modified: 0, size: 0, info: [:])
    }
}

extension AskPassage {
    /// Where the passage is, to open it there.
    public var placeHit: SearchHit {
        .place(path: hit.path, kind: hit.kind, segment: segment, loc: loc, locEnd: locEnd)
    }
}

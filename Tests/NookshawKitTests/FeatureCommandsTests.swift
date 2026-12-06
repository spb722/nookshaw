#if os(macOS)
import Foundation
import Testing
@testable import NookshawKit

/// The feature commands' requests and output (`FeatureCommands`), and their exit codes through a fake app that
/// answers like the real handlers do.
@Suite struct FeatureCommandsTests {
    /// A made-up file system: these paths exist, the ones ending in "/" are folders.
    private static let files: Set<String> = ["/work/a.txt", "/work/b c.txt", "/work/photos/", "/Users/me/x.pdf"]
    private static func state(_ path: String) -> (exists: Bool, folder: Bool) {
        files.contains(path + "/") ? (true, true) : (files.contains(path), false)
    }

    private func request(_ command: String, _ words: [String]) throws -> ControlRequest {
        try FeatureCommands.request(command, words: words, workingDirectory: "/work", exists: Self.state)
    }

    private func failure(_ command: String, _ words: [String]) -> ControlFailure? {
        do { _ = try request(command, words); return nil } catch { return error as? ControlFailure }
    }

    @Test func plainCommandsTakeNoWords() throws {
        for command in ["lock", "next", "meetings"] {
            #expect(try request(command, []).args.isEmpty)
            #expect(failure(command, ["now"])?.exitCode == 2)
        }
    }

    @Test func joinTakesAMeetingNumber() throws {
        #expect(try request("join", []).args.isEmpty)
        #expect(try request("join", ["3"]).args["n"] == .integer(3))
        for words in [["0"], ["x"], ["1", "2"], ["-1"]] { #expect(failure("join", words)?.exitCode == 2) }
    }

    @Test func shelfPathsAreMadeAbsoluteAndMustExist() throws {
        #expect(try request("shelf", []).args["action"] == .string("show"))
        #expect(try request("shelf", ["list"]).args["action"] == .string("list"))
        let add = try request("shelf", ["add", "a.txt", "./photos/../b c.txt", "/Users/me/x.pdf"])
        #expect(add.args["paths"] == .array(["/work/a.txt", "/work/b c.txt", "/Users/me/x.pdf"].map(ControlValue.string)))
        #expect(failure("shelf", ["add"])?.exitCode == 2)
        #expect(failure("shelf", ["list", "x"])?.exitCode == 2)
        #expect(failure("shelf", ["remove"])?.exitCode == 2)
        let missing = failure("shelf", ["add", "a.txt", "nope.txt"])
        #expect(missing?.code == .failed)
        #expect(missing?.message.contains("nope.txt") == true)
    }

    @Test func dupesTakesOneExistingFolder() throws {
        #expect(try request("dupes", []).args.isEmpty)
        #expect(try request("dupes", ["photos"]).args["folder"] == .string("/work/photos"))
        #expect(failure("dupes", ["a.txt"])?.exitCode == 2)
        #expect(failure("dupes", ["gone"])?.exitCode == 1)
        #expect(failure("dupes", ["photos", "more"])?.exitCode == 2)
    }

    @Test func askJoinsTheWords() throws {
        #expect(try request("ask", ["when", "does", "my lease", "end?"]).args["q"] == .string("when does my lease end?"))
        #expect(failure("ask", [])?.exitCode == 2)
        #expect(failure("ask", ["  "])?.exitCode == 2)
    }

    private func meeting(_ number: Int?, _ title: String, provider: String?) -> ControlValue {
        var fields: [String: ControlValue] = ["title": .string(title), "time": .string("10:00–10:30"),
                                              "soon": .string("in 5 min"), "all_day": .bool(false),
                                              "provider": provider.map(ControlValue.string) ?? .null]
        if let number { fields["number"] = .integer(Int64(number)) }
        return .object(fields)
    }

    @Test func meetingText() {
        #expect(FeatureCommands.text("next", .object(["meeting": meeting(nil, "Standup", provider: "meet")]))
                == "10:00–10:30  Standup  (in 5 min, Google Meet)")
        guard case .object(var linked) = meeting(nil, "Standup", provider: "meet") else { return }
        linked["link"] = .string("https://meet.google.com/abc-defg-hij")
        #expect(FeatureCommands.text("next", .object(["meeting": .object(linked)]))
                == "10:00–10:30  Standup  (in 5 min, Google Meet)\nhttps://meet.google.com/abc-defg-hij")
        let today = ControlValue.object([
            "meetings": .array([meeting(1, "Standup", provider: "zoom"), meeting(2, "Lunch", provider: nil)]),
            "all_day": .array([.object(["title": .string("Holiday"), "all_day": .bool(true)])])])
        #expect(FeatureCommands.text("meetings", today) == """
               all day  Holiday
            1. 10:00–10:30  Standup  (in 5 min, Zoom)
            2. 10:00–10:30  Lunch  (in 5 min)
            """)
    }

    @Test func shelfAndDupesText() {
        let home = NSHomeDirectory()
        let items = ControlValue.object(["items": .array([
            .object(["kind": .string("file"), "title": .string("a.txt"), "path": .string(home + "/a.txt"),
                     "missing": .bool(true)]),
            .object(["kind": .string("link"), "title": .string("example.com"), "link": .string("https://example.com/x")]),
        ])])
        #expect(FeatureCommands.text("shelf", items) == "1. a.txt  ~/a.txt  (missing)\n2. example.com  https://example.com/x")
        // Actions with only a message print it (the CLI's generic path).
        #expect(FeatureCommands.text("shelf", .object(["message": .string("Cleared.")])) == nil)

        let report = ControlValue.object([
            "groups": .array([.object(["kind": .string("exact"), "members": .array([
                .object(["path": .string("/p/a.png"), "size": .integer(2048), "keep": .bool(true)]),
                .object(["path": .string("/p/b.png"), "size": .integer(2048), "keep": .bool(false)]),
            ])])]),
            "suggested_bytes": .integer(2048)])
        let text = FeatureCommands.text("dupes", report) ?? ""
        #expect(text.contains("1. Exact copies\n   keep /p/a.png"))
        #expect(text.contains("        /p/b.png"))
        #expect(text.contains("1 exact and 0 look-alike groups"))
        #expect(text.contains("Nothing was deleted"))
    }

    @Test func askTextListsTheSources() {
        let answer = ControlValue.object([
            "answer": .string("Ends in March [1]."), "provider": .string("Local · Fake"),
            "citations": .array([.object(["number": .integer(1), "path": .string("/l/lease.pdf"), "place": .string("p. 2")])])])
        #expect(FeatureCommands.text("ask", answer) == "\n\nSources:\n[1] /l/lease.pdf, p. 2\n\n(Local · Fake)")
    }

    /// The exit codes the CLI gives for what the app's handlers throw, end to end through a socket.
    @Test func exitCodesThroughTheChannel() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fc-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("c.sock").path
        let server = ControlServer(path: path) { request, emit in
            switch request.cmd {
            case "lock": throw ControlFailure(.disabled, "Nookshaw needs Accessibility permission to lock the keyboard.")
            case "meetings": throw ControlFailure(.empty, "No more meetings today.")
            case "dupes":
                try emit("progress", ["phase": .string("waiting"), "message": .string("waiting: on battery")])
                try emit("progress", ["phase": .string("quickHash"), "message": .string("Checking file starts…")])
                return .object(["groups": .array([]), "suggested_bytes": .integer(0)])
            case "ask":
                for piece in ["Ends", " in March [1]."] { try emit("text", ["text": .string(piece)]) }
                return .object(["answer": .string("Ends in March [1]."), "citations": .array([])])
            default: throw ControlFailure(.unavailable, "`\(request.cmd)` is not available in this version of Nookshaw.")
            }
        }
        try server.start()
        defer { server.stop() }
        let client = ControlClient(path: path)
        #expect(try client.send(ControlRequest(cmd: "lock")).exitCode == 5)
        #expect(try client.send(ControlRequest(cmd: "meetings")).exitCode == 7)
        #expect(try client.send(ControlRequest(cmd: "clip")).exitCode == 4)

        let events = EventLog()
        let dupes = try client.send(try request("dupes", ["photos"])) { events.add($0) }
        #expect(dupes.exitCode == 0)
        #expect(events.messages == ["waiting: on battery", "Checking file starts…"])

        let text = EventLog()
        let ask = try client.send(try request("ask", ["when?"])) { text.add($0) }
        #expect(text.texts.joined() == "Ends in March [1].")
        #expect(ask.result.flatMap { FeatureCommands.text("ask", $0) } == "")
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ControlEvent] = []
    func add(_ event: ControlEvent) { lock.lock(); events.append(event); lock.unlock() }
    private var all: [ControlEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var messages: [String] { all.compactMap { $0.fields["message"]?.text } }
    var texts: [String] { all.compactMap { $0.fields["text"]?.text } }
}
#endif

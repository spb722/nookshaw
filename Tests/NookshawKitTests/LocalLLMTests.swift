#if !os(Windows)
import Foundation
import Testing
@testable import NookshawKit

/// `LocalLLM`'s life cycle against a stand-in for `nook generate-worker`: a shell script speaking the same JSON lines
/// (no model needed). It streams "Hello world" a word every 50 ms, stops when told to cancel, and counts a text's words
/// as its tokens. Every start appends a line to `starts`, so a test sees how often the helper was started, and every
/// generate request it gets leaves `generated-<id>`. An optional third argument delays its ready line, as a model that
/// takes a while to load does.
@Suite(.serialized) struct LocalLLMTests {
    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawLLMTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let script = #"""
        #!/bin/sh
        dir="$1"; words="$2"
        echo start >> "$dir/starts"
        sleep "${3:-0}"
        echo '{"ready":true,"info":{"model":"fake.gguf","context_tokens":4096}}'
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          case "$line" in
            *'"op":"generate"'*)
              touch "$dir/generated-$id"
              case "$line" in *'"batch":true'*) touch "$dir/batch-$id" ;; esac
              (
                for word in $words; do
                  if [ -f "$dir/cancel-$id" ]; then
                    echo "{\"id\":$id,\"done\":true,\"stats\":{\"stopped\":\"cancelled\",\"prompt_tokens\":3,\"tokens\":0,\"seconds\":0}}"
                    exit 0
                  fi
                  echo "{\"id\":$id,\"token\":\"$word \"}"
                  sleep 0.05
                done
                echo "{\"id\":$id,\"done\":true,\"stats\":{\"stopped\":\"end\",\"prompt_tokens\":3,\"tokens\":2,\"seconds\":0.1}}"
              ) &
              ;;
            *'"op":"cancel"'*) touch "$dir/cancel-$id" ;;
            *'"op":"tokenize"'*) echo "{\"id\":$id,\"ok\":true,\"counts\":[4]}" ;;
            *'"op":"quit"'*) wait; echo "{\"id\":0,\"ok\":true}"; exit 0 ;;
          esac
        done
        """#

    func makeLLM(idle: TimeInterval = 30, words: String = "Hello world", loadSeconds: Double = 0) throws -> LocalLLM {
        let helper = folder.appendingPathComponent("fake-helper.sh")
        try Self.script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        var config = LocalLLMConfig(executable: helper, arguments: [folder.path, words, "\(loadSeconds)"])
        config.idleSeconds = idle
        config.startSeconds = 10
        return LocalLLM(config, label: "Local · fake")
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    static let sixtyWords = (1...60).map { "w\($0)" }.joined(separator: " ")

    var starts: Int {
        ((try? String(contentsOf: folder.appendingPathComponent("starts"), encoding: .utf8)) ?? "")
            .split(separator: "\n").count
    }

    static func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    @Test func nothingStartsUntilTheFirstRequest() async throws {
        let llm = try makeLLM()
        defer { llm.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(!llm.isRunning)
        #expect(starts == 0)
        #expect(llm.contextTokens == 8192)   // the configured guess, until the helper says
        var text = ""
        for try await piece in llm.generate([.user("hi")], maxTokens: 10, temperature: 0) { text += piece }
        #expect(text == "Hello world ")
        #expect(llm.isRunning)
        #expect(starts == 1)
        #expect(llm.contextTokens == 4096)
        // A second request uses the same helper.
        #expect(try await llm.countTokens("four words right here") == 4)
        #expect(starts == 1)
    }

    @Test func exitsAfterTheIdleTime() async throws {
        let llm = try makeLLM(idle: 0.4)
        defer { llm.stop() }
        var pid: Int32?
        // Taken while it streams: after the stream ends the 0.4 s idle exit may already have come.
        for try await _ in llm.generate([.user("hi")], maxTokens: 10, temperature: 0) { pid = pid ?? llm.helperID }
        let helper = try #require(pid)
        #expect(await waitUntil(5) { !llm.isRunning && !Self.alive(helper) })
        // The next request starts it again.
        #expect(try await llm.countTokens("again") == 4)
        #expect(starts == 2)
    }

    @Test func aRequestPutsTheIdleExitOff() async throws {
        let llm = try makeLLM(idle: 1.5)
        defer { llm.stop() }
        _ = try await llm.countTokens("one")
        for _ in 0..<4 {
            try await Task.sleep(nanoseconds: 500_000_000)
            _ = try await llm.countTokens("again")
        }
        #expect(starts == 1)   // two seconds of requests, never 1.5 s apart
        #expect(llm.isRunning)
    }

    @Test func cancelEndsTheStream() async throws {
        let llm = try makeLLM(words: (1...60).map { "w\($0)" }.joined(separator: " "))
        defer { llm.stop() }
        var pieces = 0
        var ended: Error?
        do {
            for try await _ in llm.generate([.user("hi")], maxTokens: 100, temperature: 0) {
                pieces += 1
                if pieces == 2 { llm.cancel() }
            }
        } catch {
            ended = error
        }
        #expect(ended is CancellationError)
        #expect(pieces < 30)   // stopped soon after, not after all 60
    }

    @Test func droppingTheStreamCancelsIt() async throws {
        let llm = try makeLLM(words: Self.sixtyWords)
        defer { llm.stop() }
        let task = Task {
            var pieces = 0
            for try await _ in llm.generate([.user("hi")], maxTokens: 100, temperature: 0) { pieces += 1 }
            return pieces
        }
        // Once the helper is generating (a cancel before that is the next test's case).
        #expect(await waitUntil(5) { exists("generated-1") })
        task.cancel()
        _ = try? await task.value
        #expect(await waitUntil(3) { exists("cancel-1") })
    }

    /// Stop or a closed window while the model loads: the request is never sent, so the model generates nothing.
    @Test func aCancelWhileTheModelLoadsSendsNothing() async throws {
        let llm = try makeLLM(words: Self.sixtyWords, loadSeconds: 1)
        defer { llm.stop() }
        let task = Task {
            for try await _ in llm.generate([.user("hi")], maxTokens: 100, temperature: 0) {}
        }
        #expect(await waitUntil(5) { starts == 1 })   // loading
        task.cancel()
        _ = await task.result
        #expect(await waitUntil(5) { llm.contextTokens == 4096 })   // loaded: the helper's ready line came
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!exists("generated-1"))

        // And cancel() for everything reaches a request still waiting for the load too.
        let other = try makeLLM(words: Self.sixtyWords, loadSeconds: 1)
        defer { other.stop() }
        let stream = other.generate([.user("hi")], maxTokens: 100, temperature: 0)
        #expect(await waitUntil(5) { starts == 2 })
        other.cancel()
        await #expect(throws: CancellationError.self) { for try await _ in stream {} }
        #expect(await waitUntil(5) { other.contextTokens == 4096 })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!exists("generated-1"))   // its id is 1 too
    }

    /// AI turned off while the model loads: `stop()` ends the load instead of waiting for it, and the request ends as
    /// cancelled.
    @Test func stopWhileTheModelLoadsDoesntWaitForIt() async throws {
        let llm = try makeLLM(words: Self.sixtyWords, loadSeconds: 5)
        let stream = llm.generate([.user("hi")], maxTokens: 100, temperature: 0)
        #expect(await waitUntil(5) { starts == 1 })
        let started = Date()
        llm.stop()
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(!llm.isRunning)
        await #expect(throws: CancellationError.self) { for try await _ in stream {} }
        #expect(!exists("generated-1"))
    }

    /// A batch's requests go to the same helper marked as a batch's (it runs them at utility QoS); others aren't.
    @Test func batchRequestsAreMarked() async throws {
        let llm = try makeLLM()
        defer { llm.stop() }
        for try await _ in llm.generate([.user("hi")], maxTokens: 10, temperature: 0) {}
        for try await _ in llm.forBatch.generate([.user("hi")], maxTokens: 10, temperature: 0) {}
        #expect(llm.forBatch.label == llm.label)
        #expect(exists("generated-1") && !exists("batch-1"))
        #expect(exists("generated-2") && exists("batch-2"))
        #expect(starts == 1)
    }

    @Test func aNewIdleTimeAppliesWithoutARestart() async throws {
        let llm = try makeLLM(idle: 60)
        defer { llm.stop() }
        _ = try await llm.countTokens("one")
        llm.idleSeconds = 0.3
        _ = try await llm.countTokens("two")   // the countdown after this one uses the new time
        #expect(starts == 1)
        #expect(await waitUntil(5) { !llm.isRunning })
    }

    @Test func stopEndsTheHelperAndWhatIsRunning() async throws {
        let llm = try makeLLM(words: (1...60).map { "w\($0)" }.joined(separator: " "))
        let stream = llm.generate([.user("hi")], maxTokens: 100, temperature: 0)
        var iterator = stream.makeAsyncIterator()
        _ = try await iterator.next()
        let pid = try #require(llm.helperID)
        llm.stop()   // AI turned off
        #expect(!llm.isRunning)
        var ended: Error?
        do { while try await iterator.next() != nil {} } catch { ended = error }
        #expect(ended is CancellationError)
        #expect(await waitUntil(3) { !Self.alive(pid) })
    }

    /// The real helper (`swift build` makes it) with a tiny model from $NOOKSHAW_TEST_LLM; skipped without both.
    static let builtHelper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../.build/debug/nook").standardizedFileURL
    static let tinyModel = ProcessInfo.processInfo.environment["NOOKSHAW_TEST_LLM"]
    static let realHelperThere = FileManager.default.isExecutableFile(atPath: builtHelper.path)
        && tinyModel.map { FileManager.default.fileExists(atPath: $0) } ?? false

    @Test(.enabled(if: realHelperThere, "needs .build/debug/nook and NOOKSHAW_TEST_LLM"))
    func theRealHelperStreamsAndCancels() async throws {
        var config = LocalLLMConfig.helper(Self.builtHelper, model: URL(fileURLWithPath: Self.tinyModel!))
        config.environment["NOOKSHAW_LLM_CONTEXT"] = "512"
        config.idleSeconds = 0.5
        let llm = LocalLLM(config, label: "Local · tiny")
        defer { llm.stop() }
        var text = ""
        for try await piece in llm.generate([.user("Once upon a time")], maxTokens: 16, temperature: 0) { text += piece }
        #expect(!text.isEmpty)
        #expect(llm.contextTokens <= 512)
        #expect(try await llm.countTokens("Once upon a time") > 0)
        var pieces = 0
        var ended: Error?
        do {
            for try await _ in llm.generate([.user("Once")], maxTokens: 400, temperature: 0.8) {
                pieces += 1
                if pieces == 3 { llm.cancel() }
            }
        } catch {
            ended = error
        }
        #expect(ended is CancellationError)
        #expect(pieces < 50)
        #expect(await waitUntil(5) { !llm.isRunning })   // idle exit
    }

    @Test func aHelperThatCantStartFailsTheRequest() async throws {
        var config = LocalLLMConfig(executable: URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", #"echo '{"ready":false,"error":"no AI model"}'; exit 1"#])
        config.startSeconds = 5
        let llm = LocalLLM(config, label: "Local")
        var failure: Error?
        do {
            for try await _ in llm.generate([.user("hi")], maxTokens: 10, temperature: 0) {}
        } catch {
            failure = error
        }
        #expect("\(failure.map { "\($0)" } ?? "")".contains("no AI model"))
        #expect(!llm.isRunning)
    }
}
#endif

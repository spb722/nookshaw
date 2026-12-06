#if os(macOS)
import Darwin
import Dispatch
import Foundation
import Testing
@testable import NookshawKit

private final class ControlTestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func read() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    func update(_ body: (inout Value) -> Void) { lock.lock(); defer { lock.unlock() }; body(&value) }
}

private final class ControlTestDirectory {
    let url: URL
    var path: String { url.appendingPathComponent("control.sock").path }
    init() throws {
        // The short temp path also fits Darwin's 104-byte sun_path on CI machines.
        url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tc-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite struct ControlChannelTests {
    private func fakeServer(_ path: String, peer: @escaping ControlServer.PeerUserID = ControlServer.systemPeerUserID,
                            calls: ControlTestState<[String]> = ControlTestState([]),
                            logs: ControlTestState<[String]> = ControlTestState([]), timeout: TimeInterval = 5) -> ControlServer {
        ControlServer(path: path, readTimeout: timeout, peerUserID: peer, logger: { line in logs.update { $0.append(line) } }) { request, emit in
            calls.update { $0.append(request.cmd) }
            switch request.cmd {
            case "hello":
                return .object(["app_version": .string("test"), "protocol": .array([.integer(1)]),
                    "commands": .array([.object(["name": .string("hello"), "available": .bool(true), "reason": .null]),
                                         .object(["name": .string("stream"), "available": .bool(true), "reason": .null])])])
            case "stream":
                try emit("progress", ["value": .integer(1)])
                try emit("token", ["text": .string("answer")])
                return .object(["answer": .string("answer")])
            default: throw ControlFailure(.unknown, "Unknown command.")
            }
        }
    }

    private func connectRaw(_ path: String) throws -> Int32 {
        let fd = try ControlSocket.make()
        var address = try ControlSocket.address(path)
        guard ControlSocket.withAddress(&address, { connect(fd, $0, $1) }) == 0 else {
            close(fd); throw ControlSocket.failure("connect test socket")
        }
        try ControlSocket.timeout(fd, option: SO_SNDTIMEO, seconds: 1)
        return fd
    }

    private func staleSocket(_ path: String) throws {
        let fd = try ControlSocket.make()
        defer { close(fd) }
        var address = try ControlSocket.address(path)
        #expect(ControlSocket.withAddress(&address) { bind(fd, $0, $1) } == 0)
    }

    @Test func socketPermissionsAndCleanup() throws {
        let dir = try ControlTestDirectory()
        let server = fakeServer(dir.path)
        #expect(server.readTimeout == 5)
        try server.start()
        defer { server.stop() }
        let info = try ControlSocket.metadata(dir.path)
        #expect(info.st_mode & S_IFMT == S_IFSOCK)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(info.st_uid == geteuid())
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        // Restart and repeated stop are supported.
        try server.start()
        #expect(try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")).ok)
        server.stop()
        server.stop()
    }

    @Test func helloStreamUnknownAndVersion() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, calls: calls)
        try server.start()
        defer { server.stop() }
        let client = ControlClient(path: dir.path)
        let hello = try client.send(ControlRequest(id: "hello-id", cmd: "hello"))
        #expect(hello.id == "hello-id")
        guard case .object(let info) = hello.result else { Issue.record("Missing hello object"); return }
        #expect(info["protocol"] == .array([.integer(1)]))
        let events = ControlTestState<[ControlEvent]>([])
        let final = try client.send(ControlRequest(id: "stream-id", cmd: "stream")) { event in events.update { $0.append(event) } }
        #expect(final.ok)
        #expect(events.read().map(\.event) == ["progress", "token"])
        #expect(events.read().allSatisfy { $0.id == "stream-id" })
        #expect(final.result == .object(["answer": .string("answer")]))
        let unknown = try client.send(ControlRequest(cmd: "unregistered"))
        #expect(unknown.error?.code == .unknown)
        #expect(unknown.exitCode == 4)
        let mismatch = try client.send(ControlRequest(v: 2, id: "bad-version", cmd: "hello"))
        #expect(mismatch.id == "bad-version")
        #expect(mismatch.error?.code == .version)
        #expect(mismatch.error?.message.contains("1") == true)
        #expect(mismatch.exitCode == 6)
        #expect(calls.read() == ["hello", "stream", "unregistered"])
    }

    @Test func staleSocketRecovered() throws {
        let dir = try ControlTestDirectory()
        try staleSocket(dir.path)
        #expect(throws: ControlFailure.notRunning) { try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")) }
        let server = fakeServer(dir.path)
        try server.start()
        defer { server.stop() }
        #expect(try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")).ok)
    }

    @Test func liveSocketNeverTakenOver() throws {
        let dir = try ControlTestDirectory()
        let first = fakeServer(dir.path), second = fakeServer(dir.path)
        try first.start()
        defer { first.stop(); second.stop() }
        let before = try ControlSocket.metadata(dir.path)
        #expect(throws: ControlFailure.self) { try second.start() }
        second.stop()
        #expect(ControlSocket.sameFile(before, try ControlSocket.metadata(dir.path)))
        #expect(try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")).ok)
    }

    @Test func matchingPeerAccepted() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, peer: { _ in geteuid() }, calls: calls)
        try server.start()
        defer { server.stop() }
        #expect(try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")).ok)
        #expect(calls.read() == ["hello"])
    }

    @Test func foreignPeerRejectedWithoutHandler() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([]), logs = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, peer: { _ in geteuid() &+ 1 }, calls: calls, logs: logs)
        try server.start()
        defer { server.stop() }
        #expect(throws: ControlFailure.self) { try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")) }
        server.stop() // Drain the accept queue before inspecting the rejection log.
        #expect(calls.read().isEmpty)
        #expect(logs.read().count == 1)
        #expect(logs.read().first?.contains("another user") == true)
    }

    @Test func failedPeerLookupRejected() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, peer: { _ in throw ControlFailure(.failed, "injected") }, calls: calls)
        try server.start()
        defer { server.stop() }
        #expect(throws: ControlFailure.self) { try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")) }
        #expect(calls.read().isEmpty)
    }

    @Test func ownerCheckAndMissingSocket() throws {
        let dir = try ControlTestDirectory()
        #expect(throws: ControlFailure.notRunning) { try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")) }
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, calls: calls)
        try server.start()
        defer { server.stop() }
        let checked = ControlTestState(false)
        let client = ControlClient(path: dir.path, ownerCheck: { owner in
            checked.update { $0 = owner == geteuid() }; return false
        })
        #expect(throws: ControlFailure(.failed, "Control socket is owned by another user.")) { try client.send(ControlRequest(cmd: "hello")) }
        #expect(checked.read())
        #expect(calls.read().isEmpty)
    }

    @Test func regularFilesAndSymlinksRefusedAndPreserved() throws {
        let dir = try ControlTestDirectory()
        let target = dir.url.appendingPathComponent("file")
        try Data("keep".utf8).write(to: target)
        for path in [target.path, dir.path] {
            if path == dir.path { try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target.path) }
            #expect(throws: ControlFailure.self) { try ControlClient(path: path).send(ControlRequest(cmd: "hello")) }
            let server = fakeServer(path)
            #expect(throws: ControlFailure.self) { try server.start() }
            server.stop()
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("keep".utf8))
        }
    }

    @Test func invalidPathsRejectedBeforeSocketCreation() throws {
        let dir = try ControlTestDirectory()
        for path in [dir.path + String(repeating: "x", count: 104), dir.path + "\0suffix"] {
            #expect(throws: ControlFailure.self) { try fakeServer(path).start() }
            #expect(throws: ControlFailure.self) { try ControlClient(path: path).send(ControlRequest(cmd: "hello")) }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test(arguments: [Data("{bad}\n".utf8), Data(repeating: 120, count: 65_537)])
    func malformedAndOversizedNeverDispatch(_ payload: Data) throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, calls: calls)
        try server.start()
        defer { server.stop() }
        let fd = try connectRaw(dir.path)
        defer { close(fd) }
        try ControlSocket.write(fd, data: payload)
        var reader = ControlSocketReader()
        let reply = try ControlProtocol.decode(ControlFinal.self, from: reader.line(fd, timeout: 2))
        #expect(reply.error?.code == .usage)
        #expect(calls.read().isEmpty)
    }

    @Test func onlyFirstRequestRuns() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, calls: calls)
        try server.start()
        defer { server.stop() }
        let fd = try connectRaw(dir.path)
        defer { close(fd) }
        let first = ControlRequest(id: "first", cmd: "hello"), second = ControlRequest(id: "second", cmd: "stream")
        try ControlSocket.write(fd, data: ControlProtocol.encode(first) + ControlProtocol.encode(second))
        var reader = ControlSocketReader()
        #expect(try ControlProtocol.decode(ControlFinal.self, from: reader.line(fd, timeout: 1)).id == "first")
        #expect(throws: ControlFailure.self) { try reader.line(fd, timeout: 1) }
        #expect(calls.read() == ["hello"])
    }

    @Test func partialReadTimesOutAndDoesNotBlockOtherClients() throws {
        let dir = try ControlTestDirectory()
        let calls = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, calls: calls, timeout: 0.15)
        try server.start()
        defer { server.stop() }
        let fd = try connectRaw(dir.path)
        defer { close(fd) }
        try ControlSocket.write(fd, data: Data("{\"v\":".utf8))
        #expect(try ControlClient(path: dir.path).send(ControlRequest(cmd: "hello")).ok)
        var reader = ControlSocketReader()
        let response = try ControlProtocol.decode(ControlFinal.self, from: reader.line(fd, timeout: 2))
        #expect(response.error?.message.contains("timed out") == true)
        #expect(calls.read() == ["hello"])
    }

    @Test func stopPreservesReplacementFile() throws {
        let dir = try ControlTestDirectory()
        let server = fakeServer(dir.path)
        try server.start()
        #expect(unlink(dir.path) == 0)
        try Data("replacement".utf8).write(to: URL(fileURLWithPath: dir.path))
        server.stop()
        #expect(try String(contentsOfFile: dir.path, encoding: .utf8) == "replacement")
    }

    /// A big result (many duplicate groups, `find -n 100`) is one final line over 64 KB; it must still arrive.
    @Test func largeResponseArrivesAndOverCapIsAFailure() throws {
        let dir = try ControlTestDirectory()
        let member: ControlValue = .object(["path": .string("/Users/someone/Pictures/2024/Holiday/IMG_0001 copy.jpeg"),
                                            "kind": .string("image"), "size": .integer(2_345_678),
                                            "modified": .number(1_700_000_000.5), "keep": .bool(false)])
        let groups: ControlValue = .array(Array(repeating: .object(["kind": .string("exact"),
                                                                    "members": .array([member, member])]), count: 2000))
        let server = ControlServer(path: dir.path) { request, emit in
            switch request.cmd {
            case "large":
                try emit("progress", ["message": .string("Reading whole files…")])
                return .object(["groups": groups])
            default: return .string(String(repeating: "x", count: ControlProtocol.maximumResponseBytes + 1))
            }
        }
        try server.start()
        defer { server.stop() }
        let client = ControlClient(path: dir.path)
        let large = try client.send(ControlRequest(cmd: "large"))
        #expect(try ControlProtocol.encode(.final(large)).count > 64 * 1024 * 4)
        #expect(large.ok)
        #expect(large.result == .object(["groups": groups]))
        // Over the response cap: Nookshaw's failure (exit 1), not the user's wrong usage (exit 2).
        let huge = try client.send(ControlRequest(cmd: "huge"))
        #expect(huge.error?.code == .failed)
        #expect(huge.exitCode == 1)
        #expect(huge.error?.message.contains("too large") == true)
    }

    @Test func requestsKeepThe64KBLimit() throws {
        let dir = try ControlTestDirectory()
        let server = fakeServer(dir.path)
        try server.start()
        defer { server.stop() }
        let fd = try connectRaw(dir.path)
        defer { close(fd) }
        try ControlSocket.write(fd, data: Data(repeating: 120, count: 65_537) + Data([10]))
        var reader = ControlSocketReader()
        let final = try ControlProtocol.decode(ControlResponse.self, from: reader.line(fd, timeout: 2))
        guard case .final(let response) = final else { Issue.record("Expected a final line"); return }
        #expect(response.error?.code == .usage)
    }

    /// A terminal that stops reading (^Z) must not block the handler, which is often on the main actor.
    @Test func emitNeverBlocksOnAStalledClient() throws {
        let dir = try ControlTestDirectory()
        let outcome = ControlTestState<(slowest: TimeInterval, refused: Bool)>((0, false))
        let done = DispatchSemaphore(value: 0)
        let server = ControlServer(path: dir.path, readTimeout: 1) { _, emit in
            defer { done.signal() }
            let chunk = String(repeating: "a", count: 32 * 1024)
            for _ in 0..<200 {
                let started = Date()
                do { try emit("text", ["text": .string(chunk)]) } catch {
                    outcome.update { $0.refused = true }
                    break
                }
                let took = Date().timeIntervalSince(started)
                outcome.update { $0.slowest = max($0.slowest, took) }
            }
            return .null
        }
        try server.start()
        defer { server.stop() }
        let fd = try connectRaw(dir.path)
        defer { close(fd) }
        try ControlSocket.write(fd, data: ControlProtocol.encode(ControlRequest(cmd: "flood")))
        // Never read: the socket buffer fills at once.
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(outcome.read().refused)
        #expect(outcome.read().slowest < 0.5)
    }

    @Test func connectionsAreCapped() throws {
        let dir = try ControlTestDirectory()
        let logs = ControlTestState<[String]>([])
        let server = fakeServer(dir.path, logs: logs, timeout: 2)
        try server.start()
        defer { server.stop() }
        var idle: [Int32] = []
        defer { idle.forEach { close($0) } }
        for _ in 0..<ControlServer.maximumConnections { idle.append(try connectRaw(dir.path)) }
        let extra = try connectRaw(dir.path)
        defer { close(extra) }
        var reader = ControlSocketReader()
        #expect(throws: ControlFailure(.failed, "Control connection closed before a complete line.")) {
            try reader.line(extra, timeout: 1)
        }
        #expect(logs.read().contains { $0.contains("already open") })
    }

    // MARK: --launch

    @Test func launchStartsNookshawOnlyWhenNothingListens() throws {
        let dir = try ControlTestDirectory()
        let server = fakeServer(dir.path)
        defer { server.stop() }
        let launches = ControlTestState(0)
        try ControlClient(path: dir.path).helloOrLaunch(timeout: 2, interval: 0.05) {
            launches.update { $0 += 1 }
            try server.start()
        }
        #expect(launches.read() == 1)
        // Already running: no second launch.
        try ControlClient(path: dir.path).helloOrLaunch(timeout: 2, interval: 0.05) { launches.update { $0 += 1 } }
        #expect(launches.read() == 1)
    }

    @Test func launchGivesUpAsNotRunning() throws {
        let dir = try ControlTestDirectory()
        #expect(throws: ControlFailure.notRunning) {
            try ControlClient(path: dir.path).helloOrLaunch(timeout: 0.3, interval: 0.05) {}
        }
    }

    /// Something at the socket path that isn't ours: refused with why (exit 1), and Nookshaw isn't launched for nothing.
    @Test func launchDoesNotHideAForeignSocket() throws {
        let dir = try ControlTestDirectory()
        try Data("not a socket".utf8).write(to: URL(fileURLWithPath: dir.path))
        let launches = ControlTestState(0)
        #expect(throws: ControlFailure(.failed, "Control path is not a socket.")) {
            try ControlClient(path: dir.path).helloOrLaunch(timeout: 0.3, interval: 0.05) { launches.update { $0 += 1 } }
        }
        let staleOwner = try ControlTestDirectory()
        try staleSocket(staleOwner.path)
        #expect(throws: ControlFailure(.failed, "Control socket is owned by another user.")) {
            try ControlClient(path: staleOwner.path, ownerCheck: { _ in false })
                .helloOrLaunch(timeout: 0.3, interval: 0.05) { launches.update { $0 += 1 } }
        }
        #expect(launches.read() == 0)
    }

    /// An independent raw peer exercises the client's handling of untrusted response framing.
    @Test(arguments: ["mismatch", "partial", "oversized", "coalesced"])
    func clientChecksFakePeerResponses(_ mode: String) throws {
        let dir = try ControlTestDirectory()
        let listener = try ControlSocket.make()
        defer { close(listener) }
        var address = try ControlSocket.address(dir.path)
        #expect(ControlSocket.withAddress(&address) { bind(listener, $0, $1) } == 0)
        #expect(listen(listener, 1) == 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { finished.signal() }
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            defer { close(fd) }
            do {
                var reader = ControlSocketReader()
                let request = try ControlProtocol.decodeRequest(from: reader.line(fd, timeout: 1))
                let bytes: Data
                switch mode {
                case "mismatch": bytes = try ControlProtocol.encode(ControlFinal(id: "wrong", result: .null))
                case "partial": bytes = Data("{\"id\":".utf8)
                case "oversized": bytes = Data(repeating: 120, count: 65_537)
                default:
                    bytes = try ControlProtocol.encode(ControlEvent(id: request.id, event: "part", fields: ["text": .string("a")]))
                        + ControlProtocol.encode(ControlFinal(id: request.id, result: .string("done")))
                }
                try ControlSocket.write(fd, data: bytes)
            } catch { Issue.record("Fake peer failed: \(error)") }
        }
        let client = ControlClient(path: dir.path)
        if mode == "coalesced" {
            let events = ControlTestState<[String]>([])
            let final = try client.send(ControlRequest(cmd: "hello")) { event in events.update { $0.append(event.event) } }
            #expect(final.result == .string("done"))
            #expect(events.read() == ["part"])
        } else {
            #expect(throws: ControlFailure.self) { try client.send(ControlRequest(cmd: "hello")) }
        }
        #expect(finished.wait(timeout: .now() + 2) == .success)
    }
}
#endif

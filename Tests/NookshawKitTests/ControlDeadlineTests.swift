#if os(macOS)
import Foundation
import Testing
@testable import NookshawKit

/// The client's wait is per line: a quiet command needs its own longer wait, and a streaming one stays alive as long
/// as it sends events, however long it runs in all.
@Suite struct ControlDeadlineTests {
    private func server(_ path: String) -> ControlServer {
        ControlServer(path: path, readTimeout: 5) { request, emit in
            switch request.cmd {
            case "quiet":
                try await Task.sleep(for: .milliseconds(800))
                return .string("late")
            case "chatty":
                // 1.2 s in all, never more than 0.2 s without a line.
                for step in 0..<6 {
                    try await Task.sleep(for: .milliseconds(200))
                    try emit("progress", ["step": .integer(Int64(step))])
                }
                return .string("done")
            default: throw ControlFailure(.unknown, "Unknown command.")
            }
        }
    }

    private func socketPath() throws -> (URL, String) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("td-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("control.sock").path)
    }

    @Test func quietCommandNeedsItsOwnWait() throws {
        let (dir, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = server(path)
        try server.start()
        defer { server.stop() }
        let client = ControlClient(path: path, readTimeout: 0.3)
        #expect(throws: ControlFailure.self) { try client.send(ControlRequest(cmd: "quiet")) }
        let final = try client.send(ControlRequest(cmd: "quiet"), idleTimeout: 3)
        #expect(final.result == .string("late"))
    }

    @Test func eventsRestartTheWait() throws {
        let (dir, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = server(path)
        try server.start()
        defer { server.stop() }
        let steps = ControlTestCounter()
        let final = try ControlClient(path: path).send(ControlRequest(cmd: "chatty"), idleTimeout: 0.6) { _ in steps.add() }
        #expect(final.result == .string("done"))
        #expect(steps.value == 6)
    }

    @Test func longCommandsWaitLonger() {
        #expect(ControlCommands.idleTimeout(for: "hello") == 5)
        #expect(ControlCommands.idleTimeout(for: "find") > 5)
        #expect(ControlCommands.idleTimeout(for: "ask") >= 60)
        #expect(ControlCommands.idleTimeout(for: "dupes") >= 60)
    }
}

private final class ControlTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func add() { lock.lock(); count += 1; lock.unlock() }
}
#endif

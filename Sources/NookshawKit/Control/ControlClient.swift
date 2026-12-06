#if os(macOS)
import Darwin
import Foundation

public struct ControlClient: Sendable {
    public typealias OwnerCheck = @Sendable (_ owner: uid_t) -> Bool
    public let path: String
    public let readTimeout: TimeInterval
    private let ownerCheck: OwnerCheck

    public init(path: String, readTimeout: TimeInterval = 5,
                ownerCheck: @escaping OwnerCheck = { $0 == geteuid() }) {
        self.path = path
        self.readTimeout = readTimeout
        self.ownerCheck = ownerCheck
    }

    /// Blocking I/O: call from a CLI or a background queue, never from the app's main actor.
    /// Events are delivered as they arrive; only the final response is retained.
    /// `idleTimeout` is the wait for each line, not for the whole answer: every event line starts it again, so a long
    /// command (ask, dupes) stays alive as long as it streams progress. Nil uses `readTimeout`.
    public func send(_ request: ControlRequest, idleTimeout: TimeInterval? = nil,
                     onEvent: @Sendable (ControlEvent) throws -> Void = { _ in }) throws -> ControlFinal {
        let lineTimeout = idleTimeout ?? readTimeout
        var address = try ControlSocket.address(path)
        let info = try ControlSocket.metadata(path)
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw ControlFailure(.failed, "Control path is not a socket.") }
        guard ownerCheck(info.st_uid) else { throw ControlFailure(.failed, "Control socket is owned by another user.") }
        let fd = try ControlSocket.make()
        defer { close(fd) }
        try ControlSocket.timeout(fd, option: SO_SNDTIMEO, seconds: readTimeout)
        let connected = ControlSocket.withAddress(&address) { connect(fd, $0, $1) }
        guard connected == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { throw ControlFailure.notRunning }
            throw ControlSocket.failure("connect to control socket")
        }
        try ControlSocket.write(fd, data: ControlProtocol.encode(request))
        var reader = ControlSocketReader()
        while true {
            let line = try reader.line(fd, timeout: lineTimeout, limit: ControlProtocol.maximumResponseBytes)
            let response = try ControlProtocol.decode(ControlResponse.self, from: line, limit: ControlProtocol.maximumResponseBytes)
            guard response.id == request.id else { throw ControlFailure(.failed, "Control response id does not match the request.") }
            switch response {
            case .event(let event): try onEvent(event)
            case .final(let final): return final
            }
        }
    }

    /// `--launch`: asks `hello`; only when nothing is listening does it call `launch`, then asks again every
    /// `interval` until `timeout`. Any other problem (a socket owned by another user, a file in the way, an app that
    /// doesn't answer) is thrown at once: launching Nookshaw wouldn't fix it.
    public func helloOrLaunch(timeout: TimeInterval = 10, interval: TimeInterval = 0.25, launch: () throws -> Void) throws {
        do {
            _ = try send(ControlRequest(cmd: "hello"))
            return
        } catch let failure as ControlFailure where failure.code == .notRunning {}
        try launch()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: interval)
            do {
                _ = try send(ControlRequest(cmd: "hello"))
                return
            } catch {
                continue   // not there yet, or there but not answering yet
            }
        }
        throw ControlFailure.notRunning
    }
}
#endif

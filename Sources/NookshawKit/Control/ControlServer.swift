#if os(macOS)
import Darwin
import Dispatch
import Foundation

/// An event-driven listener with one request per connection. The caller supplies the registry
/// and a logger (the app passes log); neither request arguments nor payloads are logged here.
public final class ControlServer: @unchecked Sendable {
    public typealias Emit = @Sendable (_ event: String, _ fields: [String: ControlValue]) throws -> Void
    public typealias Handler = @Sendable (_ request: ControlRequest, _ emit: @escaping Emit) async throws -> ControlValue
    public typealias PeerUserID = @Sendable (_ descriptor: Int32) throws -> uid_t
    public typealias Logger = @Sendable (_ message: String) -> Void

    public let path: String
    public let readTimeout: TimeInterval
    private let handler: Handler
    private let peerUserID: PeerUserID
    private let logger: Logger
    private let queue = DispatchQueue(label: "Nookshaw.control.accept")
    private let queueKey = DispatchSpecificKey<Bool>()
    // All mutable listener state is confined to queue.
    private var source: (any DispatchSourceRead)?
    private var boundFile: stat?
    private var connections: [UUID: ControlConnection] = [:]
    /// Open connections at once; more are closed at accept, so idle same-user clients can't tie up GCD's threads.
    public static let maximumConnections = 8
    // umask is process-wide (other threads' new files are briefly 0600 too, which is only stricter); serialize the
    // brief bind sections of all ControlServer instances.
    private static let bindLock = NSLock()

    public init(path: String, readTimeout: TimeInterval = 5,
                peerUserID: @escaping PeerUserID = ControlServer.systemPeerUserID,
                logger: @escaping Logger = { _ in }, handler: @escaping Handler) {
        self.path = path
        self.readTimeout = readTimeout
        self.peerUserID = peerUserID
        self.logger = logger
        self.handler = handler
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { stop() }

    public static func systemPeerUserID(_ descriptor: Int32) throws -> uid_t {
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(descriptor, &user, &group) == 0 else { throw ControlSocket.failure("check control peer") }
        return user
    }

    public func start() throws {
        try onQueue {
            guard source == nil else { return }
            var address = try ControlSocket.address(path)
            try removeStaleSocket(address: &address)
            let fd = try ControlSocket.make()
            var ownsDescriptor = true
            defer { if ownsDescriptor { close(fd) } }
            Self.bindLock.lock()
            let oldMask = umask(0o077)
            let status = ControlSocket.withAddress(&address) { bind(fd, $0, $1) }
            let bindError = errno
            umask(oldMask)
            Self.bindLock.unlock()
            guard status == 0 else { errno = bindError; throw ControlSocket.failure("bind control socket") }
            boundFile = try ControlSocket.metadata(path)
            do {
                guard chmod(path, 0o600) == 0 else { throw ControlSocket.failure("protect control socket") }
                guard listen(fd, 16) == 0 else { throw ControlSocket.failure("listen on control socket") }
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ControlSocket.failure("configure listener") }
                let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                listener.setEventHandler { [weak self] in self?.acceptConnections(fd) }
                listener.setCancelHandler { close(fd) }
                source = listener
                ownsDescriptor = false
                listener.resume()
            } catch {
                unlinkOwnedSocket()
                throw error
            }
        }
    }

    /// Cancels the listener and wakes any socket reads. A registry's already-started work
    /// remains its responsibility; later emissions fail once its connection is shut down.
    public func stop() {
        onQueue {
            source?.cancel()
            source = nil
            for connection in connections.values { connection.shutdown() }
            connections.removeAll()
            unlinkOwnedSocket()
        }
    }

    private func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return try body() }
        return try queue.sync(execute: body)
    }

    private func removeStaleSocket(address: inout sockaddr_un) throws {
        let old: stat
        do { old = try ControlSocket.metadata(path) }
        catch let failure as ControlFailure where failure.code == .notRunning { return }
        try ControlSocket.validate(old, owner: geteuid())
        let probe = try ControlSocket.make()
        defer { close(probe) }
        try ControlSocket.timeout(probe, option: SO_SNDTIMEO, seconds: readTimeout)
        let status = ControlSocket.withAddress(&address) { connect(probe, $0, $1) }
        let connectError = errno
        guard status != 0 else { throw ControlFailure(.failed, "Another Nookshaw is already listening on the control socket.") }
        // Permission errors or a full backlog do not prove that the listener is dead.
        guard connectError == ECONNREFUSED || connectError == ENOENT else {
            errno = connectError
            throw ControlSocket.failure("check existing control socket")
        }
        guard let current = try? ControlSocket.metadata(path) else { return }
        guard ControlSocket.sameFile(old, current) else { throw ControlFailure(.failed, "Control socket changed during stale check.") }
        guard unlink(path) == 0 else { throw ControlSocket.failure("remove stale control socket") }
    }

    private func unlinkOwnedSocket() {
        if let boundFile, let current = try? ControlSocket.metadata(path), ControlSocket.sameFile(boundFile, current) {
            if unlink(path) != 0 { logger("Control socket cleanup failed.") }
        }
        boundFile = nil
    }

    private func acceptConnections(_ listener: Int32) {
        while source != nil {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { logger("Control accept failed.") }
                return
            }
            guard connections.count < Self.maximumConnections else {
                close(fd)
                logger("Control connection rejected: \(Self.maximumConnections) already open.")
                continue
            }
            do {
                guard try peerUserID(fd) == geteuid() else {
                    close(fd)
                    logger("Control connection rejected: peer belongs to another user.")
                    continue
                }
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                      fcntl(fd, F_SETFL, 0) == 0 else { throw ControlSocket.failure("configure connection") }
                var yes: Int32 = 1
                guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
                    throw ControlSocket.failure("configure connection")
                }
                try ControlSocket.timeout(fd, option: SO_SNDTIMEO, seconds: readTimeout)
            } catch {
                close(fd)
                logger("Control connection rejected: peer check or socket setup failed.")
                continue
            }
            let token = UUID()
            let connection = ControlConnection(fd)
            connections[token] = connection
            let handler = self.handler, logger = self.logger, timeout = readTimeout
            // Blocking reads stay off both the main actor and Swift's cooperative executor.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var requestID = ""
                do {
                    var reader = ControlSocketReader()
                    let request = try ControlProtocol.decodeRequest(from: reader.line(fd, timeout: timeout), validatingVersion: false)
                    requestID = request.id
                    try request.validateVersion()
                    Task {
                        do {
                            let result = try await handler(request) { event, fields in
                                try connection.emit(.event(ControlEvent(id: request.id, event: event, fields: fields)))
                            }
                            try connection.emit(.final(ControlFinal(id: request.id, result: result)))
                        } catch {
                            let failure = error as? ControlFailure ?? ControlFailure(.failed, "Control command failed.")
                            // The command's name and the error code only: arguments can be private (clip, ask).
                            // Nothing found is a normal answer, not a failure worth a log line.
                            if failure.code != .empty {
                                logger("Control request failed: \(ControlServer.loggable(request.cmd)) (\(failure.code.rawValue)).")
                            }
                            try? connection.emit(.final(ControlFinal(id: request.id, error: failure)))
                        }
                        connection.close()
                        self?.removeConnection(token)
                    }
                } catch {
                    logger("Control request rejected: invalid, incomplete, or unsupported request.")
                    let failure = error as? ControlFailure ?? ControlFailure(.failed, "Control request failed.")
                    try? connection.emit(.final(ControlFinal(id: requestID, error: failure)))
                    connection.close()
                    self?.removeConnection(token)
                }
            }
        }
    }

    /// A command name as the log may show it: a client can send anything there, so only a plain short name is kept.
    static func loggable(_ command: String) -> String {
        command.count <= 32 && command.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
            && !command.isEmpty ? command : "(unrecognized name)"
    }

    private func removeConnection(_ token: UUID) {
        queue.async { [weak self] in self?.connections.removeValue(forKey: token) }
    }
}
#endif

#if os(macOS)
import Darwin
import Foundation

/// Low-level calls are shared so tests can exercise the same framing against a fake peer.
enum ControlSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.contains(0), !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ControlFailure(.failed, "Control socket path is too long or invalid (maximum 103 UTF-8 bytes).")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { storage in
            storage.copyBytes(from: bytes + [0])
        }
        return address
    }

    static func withAddress<T>(_ address: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure("create socket") }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { close(fd); throw failure("protect socket descriptor") }
        var yes: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
            close(fd); throw failure("configure socket")
        }
        return fd
    }

    static func timeout(_ fd: Int32, option: Int32, seconds: TimeInterval) throws {
        let micros = max(1, Int64(seconds * 1_000_000))
        var value = timeval(tv_sec: Int(micros / 1_000_000), tv_usec: Int32(micros % 1_000_000))
        guard setsockopt(fd, SOL_SOCKET, option, &value, socklen_t(MemoryLayout.size(ofValue: value))) == 0 else {
            throw failure("set socket timeout")
        }
    }

    static func write(_ fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw failure("write control response") }
                offset += count
            }
        }
    }

    static func failure(_ operation: String) -> ControlFailure {
        ControlFailure(.failed, "Cannot \(operation): \(String(cString: strerror(errno))).")
    }

    static func metadata(_ path: String) throws -> stat {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { throw ControlFailure.notRunning }
            throw failure("inspect control socket")
        }
        return info
    }

    static func validate(_ info: stat, owner: uid_t) throws {
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw ControlFailure(.failed, "Control path is not a socket.") }
        guard info.st_uid == owner else { throw ControlFailure(.failed, "Control socket is owned by another user.") }
    }

    static func sameFile(_ a: stat, _ b: stat) -> Bool { a.st_dev == b.st_dev && a.st_ino == b.st_ino }
}

struct ControlSocketReader {
    private var pending = Data()
    /// Bytes of `pending` already known to hold no LF, so a multi-megabyte response isn't searched again on every read.
    private var searched = 0

    /// A deadline for the whole line prevents a slow sender from extending the read indefinitely.
    /// `limit` is the request limit by default; the client reads responses with `maximumResponseBytes`.
    mutating func line(_ fd: Int32, timeout: TimeInterval, limit: Int = ControlProtocol.maximumLineBytes) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if let newline = pending[(pending.startIndex + searched)...].firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                guard line.count <= limit else { throw ControlProtocol.oversized(limit) }
                pending.removeSubrange(...newline)
                searched = 0
                return line
            }
            searched = pending.count
            guard pending.count <= limit else { throw ControlProtocol.oversized(limit) }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw ControlFailure(.failed, "Control read timed out.") }
            // Wait with poll, not SO_RCVTIMEO: Darwin rejects setsockopt with EINVAL once the peer
            // has closed, which would lose a final line that is already buffered.
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, Int32(max(1, min(remaining * 1000, Double(Int32.max)))))
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw ControlSocket.failure("wait for control data") }
            guard ready > 0 else { throw ControlFailure(.failed, "Control read timed out.") }
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let count = recv(fd, &bytes, bytes.count, 0)
            if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard count > 0 else { throw ControlFailure(.failed, "Control connection closed before a complete line.") }
            pending.append(contentsOf: bytes.prefix(count))
        }
    }
}

/// Closing happens only after the reader/handler finishes; stop uses shutdown to wake blocked I/O.
/// Writes go through a serial queue, so `emit` never blocks its caller (often the main actor) on a terminal that has
/// stopped reading (^Z, a stalled pipe): the queue's write waits out `SO_SNDTIMEO` instead, and the failure surfaces
/// on the next emit. Queued events are capped, so a client that never reads can't grow memory without bound.
final class ControlConnection: @unchecked Sendable {
    let fd: Int32
    /// Events waiting to be written; the final line isn't counted, as there's only one.
    static let maximumQueuedEventBytes = 1 << 20
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "Nookshaw.control.write")
    private var closed = false
    private var descriptorClosed = false
    private var finalSent = false
    private var queuedEventBytes = 0
    private var writeFailure: ControlFailure?

    init(_ fd: Int32) { self.fd = fd }
    deinit { if !descriptorClosed { Darwin.close(fd) } }

    func emit(_ response: ControlResponse) throws {
        let data = try ControlProtocol.encode(response)
        let isFinal: Bool
        if case .final = response { isFinal = true } else { isFinal = false }
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !finalSent else { throw ControlFailure(.failed, "Control connection is finished.") }
        if let writeFailure { throw writeFailure }
        if isFinal { finalSent = true } else {
            guard queuedEventBytes + data.count <= Self.maximumQueuedEventBytes else {
                throw ControlFailure(.failed, "The terminal isn't reading Nookshaw's answer.")
            }
            queuedEventBytes += data.count
        }
        writer.async { [self] in
            var failure: ControlFailure?
            do { try ControlSocket.write(fd, data: data) } catch { failure = error as? ControlFailure }
            lock.lock()
            if !isFinal { queuedEventBytes -= data.count }
            if let failure, writeFailure == nil { writeFailure = failure }
            lock.unlock()
        }
    }

    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if !descriptorClosed { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    }

    /// Closes once the queued lines are written (or their writes have failed), never under a pending write.
    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        writer.async { [self] in
            lock.lock()
            descriptorClosed = true
            Darwin.close(fd)
            lock.unlock()
        }
    }
}
#endif

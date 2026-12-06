#if !os(Windows) && !canImport(FoundationNetworking)
import Foundation

/// A stand-in for the network: every request a session (configured with `StubURLProtocol.configuration`) makes is
/// recorded and answered by `respond`, nothing leaves the Mac. Registered globally too while a test runs, so a request
/// through `URLSession.shared` would be caught and counted as well. One test at a time (its suite is serialized).
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    /// What a stub answers: a status, headers, and body pieces sent one after another (`pause` between them).
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = ["Content-Type": "text/event-stream"]
        var pieces: [Data] = []
        var pause: TimeInterval = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [URLRequest] = []
    nonisolated(unsafe) private static var answer: @Sendable (URLRequest) -> Reply = { _ in Reply(status: 599) }
    private var stopped = false
    private let stopLock = NSLock()

    static var requests: [URLRequest] { lock.withLock { recorded } }

    /// Starts a test: no requests yet, and this answer for the ones that come.
    static func reset(_ respond: @escaping @Sendable (URLRequest) -> Reply = { _ in Reply(status: 599) }) {
        lock.withLock {
            recorded = []
            answer = respond
        }
        URLProtocol.registerClass(StubURLProtocol.self)
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }

    static func session() -> URLSession { URLSession(configuration: configuration) }

    /// Server-sent events: each `data` its own event.
    static func events(_ lines: [String]) -> [Data] {
        lines.map { Data(($0 + "\n\n").utf8) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = self.request
        // URLSession moves the body into a stream on its way here: read it back so tests can look at it.
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
            request.httpBody = body
        }
        let reply = Self.lock.withLock { () -> Reply in
            Self.recorded.append(request)
            return Self.answer(request)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let pieces = reply.pieces, pause = reply.pause
        DispatchQueue.global().async { [self] in
            for (index, piece) in pieces.enumerated() {
                if index > 0, pause > 0 { Thread.sleep(forTimeInterval: pause) }
                if stopLock.withLock({ stopped }) { return }
                client?.urlProtocol(self, didLoad: piece)
            }
            if stopLock.withLock({ stopped }) { return }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stopLock.withLock { stopped = true }
    }
}
#endif

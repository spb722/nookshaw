#if os(macOS)
import Foundation

/// JSON values keep command arguments and streamed payloads independent of the registry.
public enum ControlValue: Codable, Sendable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String)
    case array([ControlValue]), object([String: ControlValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([ControlValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: ControlValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

public enum ControlErrorCode: String, Codable, Sendable, CaseIterable {
    case failed, usage, notRunning = "not_running", unavailable, unknown, disabled, version, empty

    public var exitCode: Int32 {
        switch self {
        case .failed: 1
        case .usage: 2
        case .notRunning: 3
        case .unavailable, .unknown: 4
        case .disabled: 5
        case .version: 6
        case .empty: 7
        }
    }
}

public struct ControlFailure: Error, Codable, Sendable, Equatable, LocalizedError {
    public var code: ControlErrorCode
    public var message: String
    public var errorDescription: String? { message }
    public var exitCode: Int32 { code.exitCode }

    public init(_ code: ControlErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }

    public static let notRunning = ControlFailure(.notRunning, "Nookshaw is not running. Start it, or add --launch.")
}

public struct ControlRequest: Codable, Sendable, Equatable {
    public var v: Int
    public var id: String
    public var cmd: String
    public var args: [String: ControlValue]

    public init(v: Int = 1, id: String = UUID().uuidString, cmd: String, args: [String: ControlValue] = [:]) {
        self.v = v
        self.id = id
        self.cmd = cmd
        self.args = args
    }

    public func validateVersion() throws {
        guard v == ControlProtocol.version else {
            throw ControlFailure(.version, "Unsupported protocol version. Supported versions: 1.")
        }
    }
}

/// Event payload fields are on the wire beside `id` and `event`, as in protocol v1.
public struct ControlEvent: Codable, Sendable, Equatable {
    public var id: String
    public var event: String
    public var fields: [String: ControlValue]

    public init(id: String, event: String, fields: [String: ControlValue] = [:]) {
        self.id = id
        self.event = event
        self.fields = fields
    }

    public init(from decoder: Decoder) throws {
        var values = try [String: ControlValue](from: decoder)
        guard case .string(let id) = values.removeValue(forKey: "id"),
              case .string(let event) = values.removeValue(forKey: "event") else {
            throw ControlFailure(.usage, "Invalid event line.")
        }
        self.id = id
        self.event = event
        self.fields = values
    }

    public func encode(to encoder: Encoder) throws {
        var values = fields
        // Reserved fields cannot turn an event into a final response.
        for key in ["done", "ok", "result", "error"] { values.removeValue(forKey: key) }
        values["id"] = .string(id)
        values["event"] = .string(event)
        try values.encode(to: encoder)
    }
}

public struct ControlFinal: Codable, Sendable, Equatable {
    public var id: String
    public let done: Bool
    public let ok: Bool
    public let result: ControlValue?
    public let error: ControlFailure?
    public var exitCode: Int32 { ok ? 0 : (error?.exitCode ?? 1) }

    public init(id: String, result: ControlValue) {
        self.id = id; done = true; ok = true; self.result = result; error = nil
    }

    public init(id: String, error: ControlFailure) {
        self.id = id; done = true; ok = false; result = nil; self.error = error
    }

    enum CodingKeys: String, CodingKey { case id, done, ok, result, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        done = try c.decode(Bool.self, forKey: .done)
        ok = try c.decode(Bool.self, forKey: .ok)
        result = c.contains(.result) ? try c.decode(ControlValue.self, forKey: .result) : nil
        error = try c.decodeIfPresent(ControlFailure.self, forKey: .error)
        guard done, ok ? (result != nil && error == nil) : (error != nil && result == nil) else {
            throw ControlFailure(.usage, "Invalid final response.")
        }
    }
}

public enum ControlResponse: Codable, Sendable, Equatable {
    case event(ControlEvent), final(ControlFinal)
    public var id: String {
        switch self { case .event(let e): e.id; case .final(let f): f.id }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ControlFinal.CodingKeys.self)
        if c.contains(.done) { self = .final(try ControlFinal(from: decoder)) }
        else { self = .event(try ControlEvent(from: decoder)) }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .event(let e): try e.encode(to: encoder)
        case .final(let f): try f.encode(to: encoder)
        }
    }
}

public enum ControlProtocol {
    public static let version = 1
    /// Maximum UTF-8 JSON bytes, excluding the terminating LF.
    public static let maximumLineBytes = 64 * 1024
    /// The app's lines may be larger: a big `dupes` or `find -n` result is one final line. Requests, which the app
    /// reads from any same-user process, keep the 64 KB limit; this cap only bounds what the CLI will buffer.
    public static let maximumResponseBytes = 8 * 1024 * 1024

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encode(value, limit: maximumLineBytes)
    }

    /// The app's side: a result over the limit is the app's failure (exit 1), not the user's wrong usage.
    public static func encode(_ response: ControlResponse) throws -> Data {
        do { return try encode(response, limit: maximumResponseBytes) }
        catch let failure as ControlFailure where failure == oversized(maximumResponseBytes) {
            throw ControlFailure(.failed, "Nookshaw's answer is over 8 MB, too large to send. Ask for less "
                                 + "(a folder for dupes, a smaller -n for find).")
        }
    }

    private static func encode<T: Encodable>(_ value: T, limit: Int) throws -> Data {
        let data: Data
        do { data = try JSONEncoder().encode(value) }
        catch { throw ControlFailure(.usage, "Cannot encode control message.") }
        guard data.count <= limit else { throw oversized(limit) }
        return data + Data([10])
    }

    /// Accepts a JSON payload or one complete LF-terminated frame.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data, limit: Int = maximumLineBytes) throws -> T {
        let payload = data.last == 10 ? data.dropLast() : data[...]
        guard payload.count <= limit else { throw oversized(limit) }
        guard !payload.contains(10) else { throw ControlFailure(.usage, "Expected one JSON line.") }
        do { return try JSONDecoder().decode(type, from: payload) }
        catch let error as ControlFailure { throw error }
        catch { throw ControlFailure(.usage, "Malformed control JSON.") }
    }

    public static func decodeRequest(from data: Data, validatingVersion: Bool = true) throws -> ControlRequest {
        let request = try decode(ControlRequest.self, from: data)
        if validatingVersion { try request.validateVersion() }
        return request
    }

    static var oversized: ControlFailure { oversized(maximumLineBytes) }

    static func oversized(_ limit: Int) -> ControlFailure {
        ControlFailure(.usage, "Control line exceeds \(limit >= 1 << 20 ? "\(limit >> 20) MB" : "\(limit >> 10) KB").")
    }
}

/// Incremental framing counts bytes, including when a multibyte character crosses reads.
public struct ControlLineFramer: Sendable {
    private var pending = Data()
    public init() {}

    public mutating func append(_ data: Data) throws -> [Data] {
        var lines: [Data] = []
        for byte in data {
            if byte == 10 { lines.append(pending); pending.removeAll(keepingCapacity: true) }
            else {
                guard pending.count < ControlProtocol.maximumLineBytes else { throw ControlProtocol.oversized }
                pending.append(byte)
            }
        }
        return lines
    }

    public func finish() throws {
        guard pending.isEmpty else { throw ControlFailure(.usage, "Incomplete control line.") }
    }
}
#endif

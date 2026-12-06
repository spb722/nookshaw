#if os(macOS)
import Foundation
import Testing
@testable import NookshawKit

@Suite struct ControlProtocolTests {
    @Test func requestRoundTrip() throws {
        let request = ControlRequest(cmd: "find", args: ["q": .string("tax\n税"), "limit": .integer(10),
            "code": .bool(false), "extra": .array([.null, .number(1.5), .object(["a": .string("b")])])])
        let data = try ControlProtocol.encode(request)
        #expect(data.last == 10)
        #expect(try ControlProtocol.decodeRequest(from: data) == request)
    }

    @Test func eventAndFinalRoundTrips() throws {
        let responses: [ControlResponse] = [
            .event(ControlEvent(id: "one", event: "token", fields: ["text": .string("hello")])),
            .final(ControlFinal(id: "one", result: .object(["answer": .string("hello")]))),
            .final(ControlFinal(id: "one", result: .null)),
            .final(ControlFinal(id: "one", error: ControlFailure(.empty, "No matches.")))
        ]
        for response in responses {
            #expect(try ControlProtocol.decode(ControlResponse.self, from: ControlProtocol.encode(response)) == response)
        }
    }

    @Test func unknownFieldsIgnored() throws {
        let request = Data(#"{"v":1,"id":"x","cmd":"hello","args":{},"future":true}"#.utf8)
        #expect(try ControlProtocol.decodeRequest(from: request).cmd == "hello")
        let final = Data(#"{"id":"x","done":true,"ok":true,"result":{},"future":true}"#.utf8)
        #expect(try ControlProtocol.decode(ControlResponse.self, from: final).id == "x")
    }

    @Test(arguments: ["not json", "{}", "[]", "{\"v\":1}", "{}\n{}\n"])
    func malformedJSON(_ text: String) {
        #expect(throws: ControlFailure.self) { try ControlProtocol.decodeRequest(from: Data(text.utf8)) }
    }

    @Test func unsupportedVersion() throws {
        let request = ControlRequest(v: 99, cmd: "hello")
        #expect(throws: ControlFailure(.version, "Unsupported protocol version. Supported versions: 1.")) {
            try ControlProtocol.decodeRequest(from: ControlProtocol.encode(request))
        }
    }

    @Test func oversizedAndExactLimit() throws {
        var framer = ControlLineFramer()
        let exact = Data(repeating: 32, count: ControlProtocol.maximumLineBytes)
        #expect(try framer.append(exact).isEmpty)
        #expect(try framer.append(Data([10])) == [exact])
        #expect(throws: ControlFailure.self) { try framer.append(exact + Data([32])) }
        #expect(throws: ControlFailure.self) {
            try ControlProtocol.decodeRequest(from: exact + Data([32, 10]))
        }
        #expect(throws: ControlFailure.self) {
            try ControlProtocol.encode(ControlRequest(cmd: "find", args: ["q": .string(String(repeating: "税", count: 30_000))]))
        }
    }

    @Test func splitAndCoalescedLines() throws {
        var framer = ControlLineFramer()
        let bytes = Data("税\nsecond\nlast".utf8)
        #expect(try framer.append(bytes.prefix(1)).isEmpty)
        #expect(try framer.append(bytes.dropFirst(1)) == [Data("税".utf8), Data("second".utf8)])
        #expect(throws: ControlFailure.self) { try framer.finish() }
        #expect(try framer.append(Data([10])) == [Data("last".utf8)])
        try framer.finish()
    }

    @Test func stableExitCodes() {
        let expected: [ControlErrorCode: Int32] = [.failed: 1, .usage: 2, .notRunning: 3, .unknown: 4,
            .unavailable: 4, .disabled: 5, .version: 6, .empty: 7]
        for code in ControlErrorCode.allCases {
            #expect(code.exitCode == expected[code])
            #expect(ControlFinal(id: "x", error: ControlFailure(code, "test")).exitCode == expected[code])
        }
        #expect(ControlFinal(id: "x", result: .null).exitCode == 0)
    }

    @Test(arguments: [
        #"{"id":"x","done":false,"ok":true,"result":{}}"#,
        #"{"id":"x","done":true,"ok":false}"#,
        #"{"id":"x","done":true,"ok":true}"#,
        #"{"id":"x","done":true,"ok":true,"result":{},"error":{"code":"failed","message":"bad"}}"#
    ])
    func invalidFinalRejected(_ text: String) {
        #expect(throws: ControlFailure.self) { try ControlProtocol.decode(ControlResponse.self, from: Data(text.utf8)) }
    }
}
#endif

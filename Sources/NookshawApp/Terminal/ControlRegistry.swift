import NookshawKit
import Foundation

/// Whether a registered command can run now. A command that isn't registered at all is "not in this version".
enum ControlAvailability: Equatable {
    case available
    /// Turned off, or missing a macOS permission: the reason says how to turn it on.
    case disabled(String)
}

/// The terminal's commands, by name. Each feature registers its own (`app.terminal.registry.register`) when it starts,
/// so the channel itself never changes; only what's registered here ever runs.
final class ControlRegistry {
    typealias Handler = (_ request: ControlRequest, _ emit: @escaping ControlServer.Emit) async throws -> ControlValue

    private struct Command {
        let availability: () -> ControlAvailability
        let handler: Handler
    }

    private var commands: [String: Command] = [:]

    func register(_ name: String, availability: @escaping () -> ControlAvailability = { .available },
                  handler: @escaping Handler) {
        commands[name] = Command(availability: availability, handler: handler)
    }

    var names: [String] { commands.keys.sorted() }

    func handle(_ request: ControlRequest, emit: @escaping ControlServer.Emit) async throws -> ControlValue {
        guard let command = commands[request.cmd] else {
            if ControlCommands.names.contains(request.cmd) {
                throw ControlFailure(.unavailable, "`\(request.cmd)` is not available in this version of Nookshaw.")
            }
            throw ControlFailure(.unknown, "Unknown command.")
        }
        if case .disabled(let why) = command.availability() { throw ControlFailure(.disabled, why) }
        return try await command.handler(request, emit)
    }

    /// `hello`'s list: every protocol command (those not registered as unavailable), then any extra registered ones.
    func describe() -> ControlValue {
        let extra = names.filter { $0 != "hello" && !ControlCommands.names.contains($0) }
        return .array((ControlCommands.names + extra).map { name in
            let availability = commands[name]?.availability()
            let reason: ControlValue = switch availability {
            case nil: .string("not available in this version")
            case .disabled(let why): .string(why)
            case .available: .null
            }
            return .object(["name": .string(name), "available": .bool(availability == .available), "reason": reason])
        })
    }
}

extension ControlRequest {
    /// A string argument, trimmed; nil when it's missing, empty or not a string.
    func text(_ key: String) -> String? {
        guard case .string(let value) = args[key] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func integer(_ key: String) -> Int? {
        switch args[key] {
        case .integer(let value): Int(clamping: value)
        case .number(let value) where value.isFinite: Int(max(-1_000_000, min(1_000_000, value)))
        default: nil
        }
    }

    func flag(_ key: String) -> Bool {
        if case .bool(true) = args[key] { return true }
        return false
    }
}
